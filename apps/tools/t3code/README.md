# T3 Code

A headless [T3 Code](https://github.com/pingdotgg/t3code) server (`t3 serve`)
with Claude Code, so agents keep running while the desktop is off. Any T3
client on the tailnet connects to `https://t3.<tailnet>.ts.net`.

- **Image:** `ghcr.io/silkepilon/t3code`, built from
  [`images/t3code/`](../../../images/t3code/Dockerfile) by
  [`.github/workflows/t3code-image.yaml`](../../../.github/workflows/t3code-image.yaml).
  It holds Claude Code, `gh`, git, node 24, bun, python3, build-essential and
  ripgrep, pinned as `ARG`s and bumped by Renovate.
- **T3 and Claude Code:** follow T3's **nightly** and Claude Code's **latest**
  channel, independent of the image. See [Updates](#updates).
- **State:** the `t3code-home` Longhorn PVC is mounted as `$HOME`
  (`/home/node`). It holds T3's threads and paired sessions, the Claude and
  `gh` logins, git config, and cloned repos in `~/code`.
- **Access:** a Tailscale Ingress only. It is not on the Cloudflare tunnel or
  the LAN.

## First-time setup

After Argo CD has synced and the pod is Running, do these once. Everything
lands on the PVC and survives restarts.

```bash
# Shell into the agent's environment.
kubectl -n t3code exec -it deploy/t3code -- bash

# 1. Claude Code, with the Pro/Max subscription. Run `claude`, then /login,
#    open the printed URL on any device and paste the code back. Then /exit.
claude

# 2. GitHub: push access and PRs for gh and git.
gh auth login          # GitHub.com → HTTPS → paste a token or use the device code
gh auth setup-git

# 3. Commit identity.
git config --global user.name  "SilkePilon"
git config --global user.email "..."

# 4. Clone the repos the agents should work on.
cd ~/code && gh repo clone SilkePilon/homelab
```

## Pairing a client

Every new client (desktop app, browser, phone) needs a one-time pairing
link, valid for 5 minutes unless `--ttl` says otherwise:

```bash
kubectl -n t3code exec deploy/t3code -- \
  t3 auth pairing create --base-dir /home/node/.t3 --label laptop \
  --base-url https://t3.<tailnet>.ts.net
```

Open the printed `https://…/pair#token=…` link on the device, or paste it
into the desktop app's *Add environment*. Always pair over that HTTPS URL:
only there can the client sign its requests, which gets it a session that
renews itself (1-hour tokens, renewed while the device is used at least once
every 30 days). A client paired some other way gets a plain 30-day login
that cannot renew and then fails with *Connection failed*.

The server shows up as **homelab** (`T3CODE_ENVIRONMENT_LABEL`). See and
revoke sessions with `t3 auth session list` / `t3 auth session revoke`
(same `exec` and `--base-dir`).

## Security

Anyone who can reach this server and holds a paired session can run shell
commands with the agent's GitHub and Claude logins. Two layers keep that
closed: the tailnet ACL (only devices allowed to reach `tag:k8s`) and T3's
own pairing. The pod has no Kubernetes service-account token, runs as uid
1000 and drops all capabilities.

## Updates

**T3** updates itself. The image runs
[`t3-supervisor`](../../../images/t3code/t3-supervisor.sh) instead of `t3 serve`
directly. On boot and then every 2 hours it asks npm for the newest version on
`T3_CHANNEL` (`nightly`, the same track as the desktop app) and downloads it
with `t3 update` into `~/.t3/runtime/versions/` on the PVC. The pod does not
roll.

The restart onto a new build waits until no agent is working: no agent
process alive and nothing written for 2 minutes, or 20 minutes of silence
(`T3_IDLE_QUIET`) whatever is alive. Clients drop for the few seconds the
restart takes and reconnect on their own. If the new build does not answer
`/.well-known/t3/environment` with its version within 90 seconds, the
previous build comes back and that version is skipped. If the registry is
down, the newest version already on the PVC keeps running.

**Claude Code** updates itself through the same supervisor, on boot and on
the same 2-hour check. It installs the newest version on `CLAUDE_CHANNEL`
(`latest`; `stable` lags a few releases) with npm into
`~/.local/share/claude-code/versions/<version>/` on the PVC, runs it once with
`--version`, and then points `~/.local/bin/claude` at it. T3 starts agents as
`claude` from `PATH`, where `~/.local/bin` comes before the image's copy, so
the next agent that starts gets the new build. No restart is needed, and an
agent that is already running keeps its build. The three newest versions stay
on disk (~400MB each), plus any that an agent is still running. A build that
does not run is skipped until a newer one ships; if the registry is down, the
linked version stays.

To follow a different channel or interval, change `T3_CHANNEL`,
`CLAUDE_CHANNEL` or `T3_UPDATE_INTERVAL` in `deployment.yaml`.

```bash
kubectl -n t3code logs deploy/t3code | grep t3-supervisor   # update history
kubectl -n t3code exec deploy/t3code -- bash -c 'readlink ~/.local/bin/claude'
```

`CLAUDE_CHANNEL: off` removes the link, so agents run the image's Claude
Code again; the installed versions stay on the PVC.

**The image** (gh, toolchain, and the fallback T3 and Claude Code) does not
roll on its own. Renovate
opens a PR for each `ARG` bump in the Dockerfile, CI builds a new `latest` on
merge, and Renovate then opens a second PR moving the digest in
`deployment.yaml`. That second PR is never automerged, because a rollout kills
every agent turn running at that moment. Merge it when nothing is running.

## Troubleshooting

**A client shows *Connection failed*.** Check the server first:

```bash
curl -s https://t3.<tailnet>.ts.net/.well-known/t3/environment   # up? which version?
kubectl -n t3code logs deploy/t3code | grep -E 't3-supervisor|expired'
kubectl -n t3code exec deploy/t3code -- t3 auth session list --base-dir /home/node/.t3
```

`Rejected authenticated session credential … Session token expired`
repeating in the log means a client holds a login that has run out. Expired
sessions disappear from `session list`. Remove the environment in that client
(every route of it, or it keeps resending the old login) and pair again as
above. In the client, *Settings → Environments → Details → Copy diagnostics*
shows which step fails.

**Check the tailnet path.** `tailscale ping t3` from the client should say
`via <ip>:<port>`, not `via DERP(...)`. The proxy pod is
`kubectl -n tailscale get pod -l tailscale.com/parent-resource=t3code`.
