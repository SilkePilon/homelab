#!/bin/sh
# Runs in the pod on every node. /host is the node's root filesystem; host
# commands go through nsenter into PID 1's namespaces (see hp-node-config).
#
# 1. Makes sure every key in authorized_keys (this ConfigMap) is present for
#    the login user. Keys already there are kept; nothing is ever removed.
# 2. Writes /etc/ssh/sshd_config.d/00-homelab-hardening.conf:
#      - only hybrid post-quantum key exchange (ML-KEM / sntrup761 hybrids),
#        picked from what this node's OpenSSH actually supports
#      - only the Ed25519 host key (no RSA / ECDSA P-256)
#      - public keys only: no passwords, no keyboard-interactive, no root
#    sshd uses the FIRST value it reads for each option and reads drop-ins in
#    lexical order, so 00- wins over Fedora's 01-permitrootlogin.conf and its
#    40-redhat-crypto-policies.conf.
# 3. Validates with `sshd -t` before reloading; on failure the previous file is
#    restored and sshd is left untouched. Reload keeps open sessions.
set -eu
H=/host
host() { nsenter -t 1 -m -u -i -n -p -- "$@"; }
USER_NAME=silke
CONF=/etc/ssh/sshd_config.d/00-homelab-hardening.conf

# ── 1. authorized_keys ───────────────────────────────────────────────────────
pw=$(host getent passwd "$USER_NAME")
uid=$(echo "$pw" | cut -d: -f3); gid=$(echo "$pw" | cut -d: -f4)
home=$(echo "$pw" | cut -d: -f6)
ak="$H$home/.ssh/authorized_keys"
mkdir -p "$H$home/.ssh"
touch "$ak"
while IFS= read -r key; do
  case "$key" in ''|'#'*) continue ;; esac
  # Match on type + key material only, so a different comment is not a dupe.
  material=$(echo "$key" | awk '{print $1" "$2}')
  if ! grep -qF "$material" "$ak"; then
    echo "$key" >> "$ak"
    echo "added key $(echo "$key" | awk '{print $1" "$3}') for $USER_NAME"
  fi
done < /config/authorized_keys
chown "$uid:$gid" "$H$home/.ssh" "$ak"
chmod 700 "$H$home/.ssh"
chmod 600 "$ak"
host restorecon -R "$home/.ssh" >/dev/null 2>&1 || true   # SELinux on Fedora

# Never lock the user out: without a key in place, leave sshd alone.
if ! grep -q '^ssh-' "$ak"; then
  echo "WARNING: no keys for $USER_NAME, sshd hardening skipped"; exit 0
fi

# ── 2. sshd drop-in ──────────────────────────────────────────────────────────
avail=$(host ssh -Q kex)
kex=""
for k in mlkem768x25519-sha256 mlkem1024nistp384-sha384 mlkem768nistp256-sha256 \
         sntrup761x25519-sha512 sntrup761x25519-sha512@openssh.com; do
  echo "$avail" | grep -qx "$k" && kex="$kex,$k"
done
kex=${kex#,}
if [ -z "$kex" ]; then
  echo "WARNING: this OpenSSH has no post-quantum kex, sshd hardening skipped"; exit 0
fi

cat > /tmp/hardening.conf <<CONF_EOF
# Managed by apps/infra/node-maintenance/node-ssh (homelab repo). Do not edit.
KexAlgorithms $kex
HostKey /etc/ssh/ssh_host_ed25519_key
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
PermitRootLogin no
CONF_EOF

if cmp -s /tmp/hardening.conf "$H$CONF"; then
  echo "sshd ok on $NODE_NAME (unchanged)"; exit 0
fi
[ -e "$H$CONF" ] && cp "$H$CONF" /tmp/previous.conf
cp /tmp/hardening.conf "$H$CONF.tmp" && chmod 644 "$H$CONF.tmp" && mv "$H$CONF.tmp" "$H$CONF"
host restorecon "$CONF" >/dev/null 2>&1 || true

# ── 3. validate, then reload ─────────────────────────────────────────────────
if ! host sshd -t; then
  echo "ERROR: sshd -t failed, restoring previous config"
  if [ -e /tmp/previous.conf ]; then cp /tmp/previous.conf "$H$CONF"; else rm -f "$H$CONF"; fi
  exit 1
fi
host systemctl reload sshd 2>/dev/null || host systemctl reload ssh
echo "sshd hardened on $NODE_NAME: kex=$kex"
