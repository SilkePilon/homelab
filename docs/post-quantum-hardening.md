# Post-quantum hardening

On 2026-12-02 the NSA, CISA and the White House cyber office said AI labs had
privately disclosed findings that "impact the security of some cryptography
currently in use", and Amazon, Anthropic, Apple, Cloudflare, Google,
Microsoft, OpenAI and Oracle backed moving to the NIST post-quantum algorithms
"as soon as possible". The algorithm affected is not public. The common advice
is the same everywhere: hybrid post-quantum key exchange (X25519MLKEM768) now,
and be able to rotate signing keys fast.

This page records what was changed on 2026-12-03 and what still waits.

## Already post-quantum by default (no config)

Measured with OpenSSL 3.5 probes. Everything built on Go >= 1.24, OpenSSL >= 3.5
or OpenSSH >= 10.0 negotiates the hybrid on its own:

- k3s apiserver, kubelets, etcd, Traefik, Argo CD, ESO/Longhorn webhooks
- Cloudflare edge for every public site; Infisical EU
- node SSH, and GitHub over SSH (not over HTTPS)

Never set a curve list without the hybrid in it. Go only adds ML-KEM when
`CurvePreferences` is empty, so a "hardening" list like
`[X25519, CurveP256]` silently turns post-quantum off. If a Traefik
`TLSOption` is ever added, list `X25519MLKEM768` first. Never set
`GODEBUG=tlsmlkem=0`.

## Changed in git

| What | Where |
|---|---|
| Tailscale operator and proxies 1.106.3 (ML-KEM-768 in WireGuard handshakes) | `bootstrap/argocd/applications/tailscale.yaml` |
| Longhorn and Pi-hole UIs: Tailscale Ingress (HTTPS, X25519MLKEM768) instead of the L4 `expose` annotation | `apps/infra/longhorn/ingress.yaml`, `apps/infra/pihole/ingress.yaml` |
| cloudflared `--protocol quic --post-quantum`: no http2 or P-256 fallback. Fails closed if UDP 7844 is blocked | `apps/infra/cloudflared/deployment.yaml` |
| Pi-hole upstream over DNS-over-HTTPS via a dnscrypt-proxy sidecar (was plain UDP to 1.1.1.1) | `apps/infra/pihole/` |
| NAS SMB mount `seal` (SMB 3.1.1 encryption) | `apps/media/arr-stack/pvc.yaml` |
| Prometheus verifies the apiserver cert (dropped `insecure_skip_verify`) | `apps/infra/monitoring/prometheus.yaml` |
| sshd on every node: hybrid PQ kex only, Ed25519 host key only, keys only, no root | `apps/infra/node-maintenance/node-ssh*` |

To SSH in from a new device, add its public key to
`apps/infra/node-maintenance/node-ssh/authorized_keys`. Its client must speak
`mlkem768x25519-sha256` or `sntrup761x25519-sha512` (OpenSSH >= 9.0; most
current mobile clients do).

## Changed on the hosts (not in git)

Each node has its previous config at `/etc/rancher/k3s/config.yaml.pre-pq`.

**Servers** (`hp-elitedesk-*`), added to `/etc/rancher/k3s/config.yaml`:

```yaml
kube-apiserver-arg:
  - "tls-min-version=VersionTLS13"   # plus the existing entries
kubelet-arg:
  - "tls-min-version=VersionTLS13"   # plus the existing entries
secrets-encryption: true
etcd-arg:
  - "tls-min-version=TLS1.3"
flannel-backend: wireguard-native
```

**Agents** (`raspberrypi-5-*`): `kubelet-arg: tls-min-version=VersionTLS13`.

What that does:

- **Secrets are encrypted at rest in etcd** (AES-CBC, 256-bit key; values start
  with `k8s:enc:aescbc:v1:`). Before this, every secret ESO synced from
  Infisical sat in etcd as base64. The key lives in
  `/var/lib/rancher/k3s/server/cred/encryption-config.json` and in the
  token-encrypted bootstrap data. **An etcd snapshot can only be restored
  together with the server token.** Snapshots taken before 2026-12-03 18:50
  still hold plaintext secrets; the scheduled ones rotate out by themselves,
  and `pre-pq-hardening-*` on `hp-elitedesk-800-g5-i7` can be deleted once this
  setup has proven itself (`k3s etcd-snapshot delete <name>`).
- **TLS 1.3 only** on the apiserver (6443 and 6444), kubelets (10250) and etcd
  (2379). TLS 1.2 was the path that still allowed classical-only key exchange.
- **Pod traffic between nodes goes over WireGuard** (`flannel-wg`, UDP 51820)
  instead of plain VXLAN. WireGuard is classical Curve25519, but it beats no
  encryption on the LAN. After switching, the old `flannel.1` VXLAN interface
  had to be deleted on every node (`ip link delete flannel.1`). Its more
  specific /24 routes otherwise kept winning over the `/16` route on
  `flannel-wg`.
- **After changing the flannel backend, restart every pod.** A CNI change never
  touches running pods: everything started before the switch kept eth0 MTU
  1450 (VXLAN) while `flannel-wg` and `cni0` are 1420. Packets of 1421-1450
  bytes between two such pods on different nodes vanish. On 2026-12-04 that
  made every public site return Cloudflare 524 in browsers: their requests
  carry cookies and pass ~1.2 KB, while bare `curl` stayed small and worked.
  It also broke Longhorn replica rebuilds (`EOF`). Fixed by restarting pods
  node by node (cordon, delete pods started before the k3s restart, wait for
  Longhorn volumes healthy, uncordon). Check a pod with an ephemeral container:
  `cat /sys/class/net/eth0/mtu` must say 1420.

Status checks:

```bash
sudo k3s secrets-encrypt status        # Enabled, reencrypt_finished, hashes match
kubectl get node <n> -o jsonpath='{.metadata.annotations.flannel\.alpha\.coreos\.com/backend-type}'   # wireguard
ip route | grep 10.42                  # only cni0 and flannel-wg, no flannel.1
grep -L 1420 /sys/class/net/veth*/mtu  # on a node: empty, no pod left at MTU 1450
```

### Joining a new node

`secrets-encryption` and `flannel-backend` are k3s *critical* args: a new
server whose config differs from the cluster's is refused ("critical
configuration value mismatch between servers"). Copy the full server block
above into a new server's config before it joins. Agents need the WireGuard
kernel module (`modprobe wireguard`). Existing members do not re-check these
on restart, which is why a rolling restart was enough to switch them.

### Rolling back

Put back `config.yaml.pre-pq` and restart. For secrets encryption, run
`k3s secrets-encrypt disable`, restart all servers, then `k3s secrets-encrypt
reencrypt` and restart again, before removing the config line. Flannel back to
VXLAN means the same rolling restart, then deleting `flannel-wg`.

## Signatures: rotation plan

Signatures cannot be attacked retroactively, so they only need replacing
before a break. Nothing below has a post-quantum option in k3s, GitHub or the
WebPKI yet, so the control is **how fast keys can be rotated**.

| Asset | Today | Next step |
|---|---|---|
| k3s CAs (server, client, request-header, etcd) | ECDSA P-256, valid to 2036-05-30 | Runbook below. P-384 is the interim choice the NSA advisory still exempts. ML-DSA once k3s is built with Go >= 1.27 and Kubernetes supports it |
| Service-account token signing key | RSA-2048 | Rotate together with the CAs |
| Node SSH host keys | Ed25519 only (RSA/ECDSA no longer served) | `ssh-mldsa44-ed25519` host keys once nodes run OpenSSH >= 10.6 (Fedora 45 has it; Debian 13 is on 10.0) |
| Tailnet and public certs | Let's Encrypt ECDSA P-256 | Let's Encrypt Merkle Tree Certificates (production planned 2027) |

### Runbook: rotate the k3s CAs

From <https://docs.k3s.io/cli/certificate#certificate-authority-ca-certificates>:

1. Take an etcd snapshot and back up `/var/lib/rancher/k3s/server/tls` on a
   server.
2. Generate new CAs into a staging dir with the upstream script. It reads the
   current CAs from the k3s data dir and **cross-signs the new root with the old
   one**, so there is a continuous chain of trust:

   ```bash
   curl -sL https://github.com/k3s-io/k3s/raw/main/contrib/util/generate-custom-ca-certs.sh -o gen-ca.sh
   # P-256 by default; for P-384 change the two `ecparam -name prime256v1`
   # lines to secp384r1 before running.
   sudo DATA_DIR=/opt/k3s bash gen-ca.sh
   ```
3. Load them: `sudo k3s certificate rotate-ca --path=/opt/k3s/server`. Without
   `--force`, k3s checks that the new CAs chain to the old ones.
4. Restart k3s on the servers one at a time, then the agents. Pods that talk to
   the apiserver pick up the new bundle on restart.
5. Copy the new `/etc/rancher/k3s/k3s.yaml` to wherever a direct kubeconfig is
   used. The Tailscale API proxy route is unaffected.

A new root that is **not** cross-signed needs `--force`, a new join token on
every node and a restart of all pods. Avoid that path unless the old root is
compromised. Rehearse this on a throwaway k3s VM before it is needed for real.
