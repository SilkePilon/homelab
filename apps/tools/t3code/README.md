# T3 Code

A headless [T3 Code](https://github.com/pingdotgg/t3code) server (`t3 serve`)
with Claude Code, so agents keep running while the desktop is off. Any T3
client on the tailnet connects to `https://t3.<tailnet>.ts.net`.

- **Image:** `ghcr.io/silkepilon/t3code`, built from
  [`images/t3code/`](../../../images/t3code/Dockerfile) by
  [`.github/workflows/t3code-image.yaml`](../../../.github/workflows/t3code-image.yaml).
  It holds `gh`, git, node 26, bun, python3, build-essential and ripgrep,
  pinned as `ARG`s and bumped by Renovate. Claude Code is not in the image;
  it lives on the PVC (see [Updates](#updates)).
- **T3 and providers:** updated by T3 itself, from any paired client, the
  same way as any other machine. See [Updates](#updates).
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

T3 and its providers update the way they do on any other machine: from a
client. *Update everything* in the laptop's desktop app (or the update
button on the homelab environment, or a provider's update button) updates
this server too. Nothing here checks for updates on a schedule.

**T3.** The image does not run `t3 serve` directly. Its entrypoint,
[`t3-entrypoint`](../../../images/t3code/t3-entrypoint.sh), starts T3's own
service launcher (`t3 __service-launcher`), which is what `t3 service
install` sets up under systemd on a normal Linux machine. The launcher runs
`t3 serve` as its child over an IPC channel, and a server that has that
channel offers remote updates. A bare `t3 serve` does not: clients skip it
with *Remote updates require the T3 Code background service*.

On an update the server downloads the client's version into
`~/.t3/runtime/versions/` on the PVC, and the launcher backs up the
database, starts the new build as a trial and commits it, or rolls back to
the old one. The pod does not roll. Clients drop for the few seconds the
switch takes and reconnect; T3 resumes the threads that were running. The
launcher records the build it settled on in
`~/.t3/runtime/service-state.json`, and after a pod restart the entrypoint
starts the launcher from that build.

The server must be on the client's update track (nightly) for *Update
everything* to include it. `T3_CHANNEL` in `deployment.yaml` only picks the
track for a fresh volume.

**Providers.** T3 updates a provider CLI where it is installed, so every CLI
lives on the PVC: Claude Code is an npm global install in `~/.local`
(`NPM_CONFIG_PREFIX`), put there by the entrypoint on first start, and
whatever T3 or an agent installs later with `npm i -g` lands there too. T3
then updates Claude Code with `npm install -g --prefix /home/node/.local`.
Nothing provider-specific is baked into the image, so a new provider needs
no change here.

T3 builds its `PATH` from a login shell, and Debian's `/etc/profile` resets
`PATH`. The image puts `~/.local/bin` back first in
`/etc/profile.d/home-local-bin.sh`. Without it T3 finds a root-owned copy in
`/usr/local` first and its update fails with `EACCES`.

```bash
kubectl -n t3code exec deploy/t3code -- cat /home/node/.t3/runtime/service-state.json
kubectl -n t3code exec deploy/t3code -- bash -lc 'readlink -f "$(command -v claude)"'
```

**The image** (gh, toolchain, and the bootstrap `t3`) does not roll on its
own. Renovate opens a PR for each `ARG` bump in the Dockerfile, CI builds a
new `latest` on merge, and Renovate then opens a second PR moving the digest
in `deployment.yaml`. That second PR is never automerged, because a rollout
kills every agent turn running at that moment. Merge it when nothing is
running.

## Troubleshooting

**A client shows *Connection failed*.** Check the server first:

```bash
curl -s https://t3.<tailnet>.ts.net/.well-known/t3/environment   # up? which version?
kubectl -n t3code logs deploy/t3code | grep -E 't3-entrypoint|service-launcher|expired'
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
