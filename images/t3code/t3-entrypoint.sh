#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Starts T3 Code the way `t3 service install` does on a normal Linux machine:
# under T3's own service launcher (`t3 __service-launcher`), not as a bare
# `t3 serve`. There is no systemd in the pod, so tini runs the launcher
# directly; the launcher then runs `t3 serve` as its child over an IPC channel.
#
# That IPC channel is what turns on T3's remote updates. A server that sees it
# reports the "boot-service" update method, so any paired client (the laptop's
# desktop app, Update everything) can update it: the server downloads the new
# runtime to ~/.t3/runtime/versions/, the launcher backs up the database,
# starts the new build as a trial, and commits it or rolls back to the old
# one. A bare `t3 serve` reports no method, and clients skip it.
#
# The launcher records the build it settled on in
# ~/.t3/runtime/service-state.json. After a pod restart this script starts
# the launcher from that build, the way `t3 update` repoints a systemd unit.
#
# Provider CLIs (Claude Code and anything an agent or T3 installs with
# `npm i -g`) live in ~/.local on the PVC, which the server can write, so
# T3's own provider updates work here too. See the Dockerfile for the PATH.
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

T3_HOME=${T3CODE_HOME:-$HOME/.t3}
# Only used to pick a build for a fresh volume. After that, clients decide.
T3_CHANNEL=${T3_CHANNEL:-nightly}
VERSIONS=$T3_HOME/runtime/versions
STATE=$T3_HOME/runtime/service-state.json
WORKDIR=$HOME/code

log() { echo "[t3-entrypoint] $*" >&2; }

# A runtime T3 finished installing: the binary plus a sentinel naming it.
complete() {
  [ -x "$VERSIONS/$1/t3" ] && [ "$(cat "$VERSIONS/$1/.install-complete" 2>/dev/null)" = "$1" ]
}

newest_complete() {
  local dir v
  for dir in "$VERSIONS"/*/; do
    v=$(basename "$dir")
    complete "$v" && echo "$v"
  done | sort -V | tail -n 1
}

mkdir -p "$WORKDIR" "$VERSIONS" "$HOME/.local/bin"

# ── Leftovers from the old t3-supervisor ────────────────────────────────────
# It kept Claude Code in ~/.local/share/claude-code/versions/ behind a
# ~/.local/bin/claude symlink. npm would refuse to replace that link, and T3
# cannot update a copy outside an npm prefix.
link=$HOME/.local/bin/claude
if [ -L "$link" ] && [[ "$(readlink "$link")" == "$HOME/.local/share/claude-code/"* ]]; then
  log "removing t3-supervisor's Claude Code copies"
  rm -f "$link"
  rm -rf "$HOME/.local/share/claude-code"
fi

# ── Claude Code ─────────────────────────────────────────────────────────────
# Installed once with npm into the PVC prefix (NPM_CONFIG_PREFIX=~/.local).
# T3 sees the npm global install and updates it in place with
# `npm install -g --prefix ~/.local`, from any client.
if [ ! -e "$HOME/.local/lib/node_modules/@anthropic-ai/claude-code/package.json" ]; then
  log "installing Claude Code into ~/.local"
  timeout 300 npm install -g --no-audit --no-fund --loglevel=error \
    --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code@latest >&2 ||
    log "Claude Code install failed; the claudeAgent provider stays unavailable until it is installed"
fi

# ── T3 runtime ──────────────────────────────────────────────────────────────
active=$(jq -r '.activeVersion // empty' "$STATE" 2>/dev/null)
if [ -n "$active" ] && ! complete "$active"; then
  log "selected t3 $active is missing or incomplete"
  active=
fi
[ -n "$active" ] || active=$(newest_complete)

# A fresh volume: download the channel's newest build with the image's t3.
if [ -z "$active" ]; then
  tag=$T3_CHANNEL
  [ "$tag" = stable ] && tag=latest
  target=$(timeout 60 npm view "t3@$tag" version 2>/dev/null)
  if [ -z "$target" ]; then
    log "no t3 runtime on the volume and the npm registry is unreachable"
    exit 1
  fi
  log "installing t3 $target ($T3_CHANNEL)"
  t3 update "$target" --channel "$T3_CHANNEL" --base-dir "$T3_HOME" \
    --allow-downgrade --yes >&2 || { log "install of t3 $target failed"; exit 1; }
  complete "$target" || { log "t3 $target did not install completely"; exit 1; }
  active=$target
fi

# t3 serve prints a one-time pairing token, its URL and a QR code on every
# start. They name the pod IP, which no client can reach, and a token does
# not belong in the cluster's logs. Pair with `t3 auth pairing create`.
redact() {
  LC_ALL=C grep --line-buffered -avE \
    '^(Connection string|Token|Pairing URL|App link):|^[[:space:]█▀▄]+$'
}

log "starting the service launcher from t3 $active"
cd "$WORKDIR" || exit 1
# exec keeps the launcher as tini's child, so SIGTERM reaches it directly and
# it stops the server cleanly.
exec "$VERSIONS/$active/t3" __service-launcher --base-dir "$T3_HOME" > >(redact) 2>&1
