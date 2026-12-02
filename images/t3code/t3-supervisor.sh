#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Runs `t3 serve` from the newest build on $T3_CHANNEL and keeps it current
# without cutting agents off.
#
# The t3 baked into the image is only the bootstrapper: `t3 update` downloads
# releases to $T3_HOME/runtime/versions/<version>/t3, which is on the PVC.
# Every $T3_UPDATE_INTERVAL seconds this asks npm for the channel's newest
# version and downloads it. The restart onto it waits until no agent is
# working (see idle), so a new nightly never kills a running turn. Connected
# clients still drop for the few seconds the restart takes, and reconnect.
#
# After a restart the new build must answer /.well-known/t3/environment with
# its own version within $T3_HEALTH_TIMEOUT seconds, or the previous build
# comes back and the new one is skipped until a newer one ships.
#
# If the registry is unreachable at boot, the newest version already on the
# PVC runs, and failing that the baked-in one.
#
# Claude Code follows $CLAUDE_CHANNEL the same way, on the same schedule (see
# update_claude). T3 starts every agent as `claude` from PATH, and
# ~/.local/bin comes before the image's /usr/local/bin, so a symlink there
# moved onto the new build takes effect on the next agent start. No restart:
# a running agent keeps the build it started with.
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

T3_HOME=${T3_HOME:-$HOME/.t3}
T3_CHANNEL=${T3_CHANNEL:-nightly}
T3_UPDATE_INTERVAL=${T3_UPDATE_INTERVAL:-7200}
T3_KEEP_VERSIONS=${T3_KEEP_VERSIONS:-3}
# An agent that has written nothing for this long counts as idle even if its
# process is still alive.
T3_IDLE_QUIET=${T3_IDLE_QUIET:-1200}
T3_HEALTH_TIMEOUT=${T3_HEALTH_TIMEOUT:-90}
PORT=3773
WORKDIR=$HOME/code
VERSIONS=$T3_HOME/runtime/versions
USERDATA=$T3_HOME/userdata
HEALTH_URL=http://127.0.0.1:$PORT/.well-known/t3/environment

# latest | stable | next (npm dist-tags of @anthropic-ai/claude-code), or off
# to drop the link and run the image's Claude Code.
CLAUDE_CHANNEL=${CLAUDE_CHANNEL:-latest}
CLAUDE_KEEP_VERSIONS=${CLAUDE_KEEP_VERSIONS:-3}
CLAUDE_VERSIONS=$HOME/.local/share/claude-code/versions
CLAUDE_LINK=$HOME/.local/bin/claude

log() { echo "[t3-supervisor] $*" >&2; }

# npm dist-tags are named after the channel, except stable, which is `latest`.
dist_tag() { [ "$T3_CHANNEL" = stable ] && echo latest || echo "$T3_CHANNEL"; }

latest_version() {
  npm view "t3@$(dist_tag)" version 2>/dev/null
}

# Echoes the binary for $1, downloading it first if it is not on the PVC.
# The server prunes runtimes it is not running, so a build downloaded earlier
# may be gone by the time it is needed; this fetches it again.
install_version() {
  local v=$1
  # `t3 update` refuses the version it is itself; the image already has it.
  if [ "$v" = "$(t3 --version 2>/dev/null | awk '{print $2}' | sed 's/^v//')" ]; then
    command -v t3
    return
  fi
  if [ ! -x "$VERSIONS/$v/t3" ]; then
    log "installing t3 $v ($T3_CHANNEL)"
    t3 update "$v" --channel "$T3_CHANNEL" --base-dir "$T3_HOME" \
      --allow-downgrade --yes >&2 || return 1
  fi
  [ -x "$VERSIONS/$v/t3" ] && echo "$VERSIONS/$v/t3"
}

newest_installed() {
  ls -1 "$VERSIONS" 2>/dev/null | sort -V | tail -n 1
}

# Keep the running version plus the newest few; each is ~100MB.
prune() {
  ls -1 "$VERSIONS" 2>/dev/null | sort -V | head -n "-$T3_KEEP_VERSIONS" |
    while read -r old; do
      [ "$old" = "$running" ] || [ "$old" = "$pending" ] || rm -rf "${VERSIONS:?}/$old"
    done
}

# The Claude Code version ~/.local/bin/claude points at; empty means the
# image's, which is also what PATH falls through to if the link is broken.
claude_linked() {
  local target
  [ -x "$CLAUDE_LINK" ] || return 0
  target=$(readlink "$CLAUDE_LINK" 2>/dev/null) || return 0
  target=${target#"$CLAUDE_VERSIONS"/}
  echo "${target%%/*}"
}

# Install the newest Claude Code on $CLAUDE_CHANNEL into its own directory on
# the PVC, check that it runs, then point ~/.local/bin/claude at it. The link
# is swapped with a rename, so no agent ever starts on a half-written build.
# A build that installs but does not report its own version is skipped until
# a newer one ships; a failed download is retried next round.
update_claude() {
  local v current dir exe got
  if [ "$CLAUDE_CHANNEL" = off ]; then
    [ -L "$CLAUDE_LINK" ] && rm -f "$CLAUDE_LINK" && log "claude-code updates off; using the image's"
    return 0
  fi
  current=$(claude_linked)
  v=$(timeout 60 npm view "@anthropic-ai/claude-code@$CLAUDE_CHANNEL" version 2>/dev/null)
  if [ -z "$v" ]; then
    log "claude-code update check failed; staying on ${current:-image}"
    return
  fi
  { [ "$v" = "$current" ] || [ "$v" = "$claude_bad" ]; } && return

  dir=$CLAUDE_VERSIONS/$v
  exe=$dir/node_modules/@anthropic-ai/claude-code/bin/claude.exe
  if [ "$("$exe" --version 2>/dev/null | awk '{print $1}')" != "$v" ]; then
    log "installing claude-code $v ($CLAUDE_CHANNEL)"
    rm -rf "${dir:?}"
    if ! timeout 180 npm install --prefix "$dir" --no-save --no-package-lock \
        --no-audit --no-fund --loglevel=error "@anthropic-ai/claude-code@$v" >/dev/null; then
      log "install of claude-code $v failed; staying on ${current:-image}"
      rm -rf "${dir:?}"
      return
    fi
  fi
  got=$("$exe" --version 2>/dev/null | awk '{print $1}')
  if [ "$got" != "$v" ]; then
    log "claude-code $v does not run (got '${got}'); staying on ${current:-image}"
    claude_bad=$v
    rm -rf "${dir:?}"
    return
  fi

  mkdir -p "${CLAUDE_LINK%/*}"
  ln -sfn "$exe" "$CLAUDE_LINK.new" && mv -Tf "$CLAUDE_LINK.new" "$CLAUDE_LINK"
  log "claude-code ${current:-image} -> $v"
  prune_claude "$v"
}

# Keep the linked version plus the newest few (~400MB each), and never one an
# agent still runs: the build may read files next to its binary.
prune_claude() {
  ls -1 "$CLAUDE_VERSIONS" 2>/dev/null | sort -V | head -n "-$CLAUDE_KEEP_VERSIONS" |
    while read -r old; do
      [ "$old" = "$1" ] && continue
      find /proc/[0-9]*/exe -maxdepth 0 -lname "$CLAUDE_VERSIONS/$old/*" \
        2>/dev/null | grep -q . && continue
      rm -rf "${CLAUDE_VERSIONS:?}/$old"
    done
}

# Seconds since any agent last wrote to its provider event log. A working
# turn streams events into these continuously.
quiet_for() {
  local newest
  newest=$(find "$USERDATA/logs/provider" -type f -printf '%T@\n' 2>/dev/null |
    sort -n | tail -n 1)
  [ -n "$newest" ] || { echo 999999; return; }
  echo $(($(date +%s) - ${newest%.*}))
}

# Agent processes the running server has alive, from its own process
# registry. The registry's owner is the server process, which is $server_pid
# for a downloaded build but a child of it for the image's npm launcher, so
# match anything in the server's process group. Errors count as busy.
live_agents() {
  local files=("$USERDATA"/provider-processes/*.json) pids
  [ -e "${files[0]}" ] || { echo 0; return; }
  pids=$(pgrep -g "$server_pid" | jq -sc .) || { echo 1; return; }
  jq -s --argjson pids "$pids" \
    '[.[] | select(.owner.pid as $p | $pids | index($p)) | .processes | length] | add // 0' \
    "${files[@]}" 2>/dev/null || echo 1
}

# Idle: no agent process and two quiet minutes, or $T3_IDLE_QUIET seconds
# quiet whatever is alive (a provider can keep its process between turns).
idle() {
  local quiet
  quiet=$(quiet_for)
  { [ "$(live_agents)" -eq 0 ] && [ "$quiet" -ge 120 ]; } ||
    [ "$quiet" -ge "$T3_IDLE_QUIET" ]
}

# t3 serve prints a one-time pairing token, its URL and a QR code on every
# start. They name the pod IP, which no client can reach, and a token does
# not belong in the cluster's logs. Pair with `t3 auth pairing create`.
redact() {
  LC_ALL=C grep --line-buffered -avE \
    '^(Connection string|Token|Pairing URL|App link):|^[[:space:]█▀▄]+$'
}

server_pid=
running=
bin=
pending=
bad=
claude_bad=

start_server() {
  local b=$1
  log "starting $("$b" --version 2>/dev/null)"
  # Own process group: the npm-installed t3 is a launcher that spawns the real
  # server and does not forward SIGTERM, so stop_server signals the group.
  setsid "$b" serve --host 0.0.0.0 --port "$PORT" --base-dir "$T3_HOME" "$WORKDIR" \
    > >(redact) 2>&1 &
  server_pid=$!
}

# SIGTERM the whole group, give it 20s to flush SQLite, then SIGKILL, so the
# next server never races the old one for the port.
stop_server() {
  [ -n "$server_pid" ] || return 0
  kill -TERM -- "-$server_pid" 2>/dev/null
  local i
  for i in $(seq 1 40); do
    kill -0 -- "-$server_pid" 2>/dev/null || break
    sleep 0.5
  done
  kill -KILL -- "-$server_pid" 2>/dev/null
  wait "$server_pid" 2>/dev/null
  server_pid=
}

# True once the server answers as version $1 ("image" accepts any version).
wait_healthy() {
  local want=$1 got deadline=$((SECONDS + T3_HEALTH_TIMEOUT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    kill -0 "$server_pid" 2>/dev/null || return 1
    got=$(curl -fsS --max-time 5 "$HEALTH_URL" 2>/dev/null |
      jq -r '.serverVersion // empty' 2>/dev/null)
    if [ -n "$got" ] && { [ "$want" = image ] || [ "$got" = "$want" ]; }; then
      return 0
    fi
    sleep 2
  done
  return 1
}

# Restart onto $pending; on a failed health check, back onto what ran before.
switch_to_pending() {
  local old=$running new_bin
  if ! new_bin=$(install_version "$pending"); then
    log "t3 $pending is no longer installable; staying on $running"
    pending=
    return
  fi
  log "updating $running -> $pending (agents idle)"
  stop_server
  start_server "$new_bin"
  if wait_healthy "$pending"; then
    running=$pending
    bin=$new_bin
  else
    log "t3 $pending did not come up healthy; rolling back to $old"
    bad=$pending
    stop_server
    if [ "$old" != image ] && new_bin=$(install_version "$old"); then
      bin=$new_bin
    else
      running=image
      bin=$(command -v t3)
    fi
    start_server "$bin"
  fi
  pending=
  prune
}

trap 'log "shutting down"; stop_server; exit 0' TERM INT

mkdir -p "$WORKDIR" "$VERSIONS" "$CLAUDE_VERSIONS"

# Before the server starts, so its first Claude probe sees the new build.
update_claude

target=$(latest_version)
if [ -n "$target" ]; then
  bin=$(install_version "$target") && running=$target
fi
if [ -z "$bin" ]; then
  running=$(newest_installed)
  if [ -n "$running" ]; then
    log "registry or install failed; falling back to installed $running"
    bin=$VERSIONS/$running/t3
  else
    log "registry or install failed; falling back to the image's t3"
    running=image
    bin=$(command -v t3)
  fi
fi
start_server "$bin"
# Nothing is running yet at boot, so a broken build costs nothing to back out
# of: fall back to the image's t3 instead of crash-looping on it.
if [ "$running" != image ] && ! wait_healthy "$running"; then
  log "t3 $running did not come up healthy; falling back to the image's t3"
  bad=$running
  stop_server
  running=image
  bin=$(command -v t3)
  start_server "$bin"
fi
prune

next_check=$((SECONDS + T3_UPDATE_INTERVAL))
next_idle_check=0
while :; do
  # Short sleeps in the background so SIGTERM is handled within a second.
  sleep 5 &
  wait $! 2>/dev/null

  if ! kill -0 "$server_pid" 2>/dev/null; then
    wait "$server_pid"
    code=$?
    log "t3 serve exited with $code"
    exit "$code"
  fi

  if [ -n "$pending" ] && [ "$SECONDS" -ge "$next_idle_check" ]; then
    next_idle_check=$((SECONDS + 60))
    idle && switch_to_pending
  fi

  [ "$SECONDS" -ge "$next_check" ] || continue
  next_check=$((SECONDS + T3_UPDATE_INTERVAL))

  update_claude

  target=$(latest_version)
  if [ -z "$target" ]; then
    log "update check failed; staying on $running"
    continue
  fi
  if [ "$target" = "$running" ] || [ "$target" = "$pending" ] || [ "$target" = "$bad" ]; then
    continue
  fi

  if install_version "$target" >/dev/null; then
    pending=$target
    log "t3 $target downloaded; restarting onto it once no agent is working"
  else
    log "install of $target failed; staying on $running"
  fi
done
