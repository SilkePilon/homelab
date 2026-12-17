# Hermes Agent

Self-hosted [Nous Research Hermes Agent](https://github.com/NousResearch/hermes-agent) running with:

- **Anthropic Claude** (default) and **Google Gemini** (secondary / switchable anytime)
- **Gateway Webapp** (browser-hosted Hermes Desktop workspace on `:9120`, replacing the deprecated legacy dashboard on `:9119`) on the tailnet: `https://hermes.tailac6043.ts.net`
- **Hermes Desktop** remote-gateway support on the same tailnet URL (using `HERMES_DASHBOARD_SESSION_TOKEN`)
- **OpenAI-compatible HTTP API** on the tailnet: `https://hermes-api.tailac6043.ts.net/v1` (and in-cluster at `http://hermes.hermes.svc.cluster.local:8642/v1`)
- **Signal bot** via a loopback-only native `signal-cli` HTTP/JSON-RPC + SSE sidecar (GraalVM native binary, no JVM)

Both the Hermes data (`/opt/data`, 10Gi) and `signal-cli` state (`/data`, 1Gi) live on 3-replica Longhorn PVCs. The pod schedules on the `amd64` EliteDesks (`kubernetes.io/arch: amd64`), staying HA across all three nodes.

## 1. Secrets in Infisical (`/hermes`)

Create folder `/hermes` in Infisical (`homelab` / `prod`). External Secrets Operator syncs every key in that folder into `hermes-secret`, which is injected into Hermes via `envFrom`.

| Key | Required | Purpose |
| --- | --- | --- |
| `ANTHROPIC_API_KEY` | Yes | Direct Anthropic API key (`sk-ant-...`) |
| `GEMINI_API_KEY` | Yes | Google AI Studio Gemini API key |
| `HERMES_DASHBOARD_BASIC_AUTH_USERNAME` | Yes | Webapp login username (required on non-loopback bind) |
| `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` | Yes | Webapp login password |
| `HERMES_DASHBOARD_BASIC_AUTH_SECRET` | Recommended | Signing key (`openssl rand -base64 32`) so browser logins survive pod restarts |
| `HERMES_DASHBOARD_SESSION_TOKEN` | Optional | Bearer token (`openssl rand -hex 32`) for connecting the native **Hermes Desktop** app remotely to `https://hermes.tailac6043.ts.net` |
| `API_SERVER_KEY` | Yes | Bearer token for the OpenAI-compatible `/v1` API (`openssl rand -hex 32`) |
| `SIGNAL_ACCOUNT` | For Signal | E.164 phone number linked in `signal-cli`, e.g. `+31612345678` |
| `SIGNAL_ALLOWED_USERS` | For Signal | Comma-separated E.164 numbers or UUIDs allowed to DM Hermes |
| `SIGNAL_GROUP_ALLOWED_USERS` | Optional | Comma-separated group IDs (omit to disable groups) |

After adding/editing secrets in Infisical, force an immediate sync and restart Hermes to load the new env vars:

```bash
kubectl -n hermes annotate externalsecret hermes-secret force-sync="$(date +%s)" --overwrite
kubectl -n hermes rollout restart deploy/hermes
```

## 2. Link Signal (one-time)

Hermes connects to the `signal-cli` sidecar on `http://127.0.0.1:8080`. Link your phone as a secondary device (your phone remains the primary Signal device):

```bash
kubectl -n hermes exec -it deploy/hermes -c signal-cli -- \
  /data/bin/signal-cli --config /data/state link -n "HermesAgent"
```

This prints a `sgnl://linkdevice?...` URI. Turn it into a QR code on your workstation (e.g. `qrencode -t ANSIUTF8 '<uri>'`) and scan it in **Signal → Settings → Linked Devices → Link New Device**.

Then make sure `SIGNAL_ACCOUNT` and `SIGNAL_ALLOWED_USERS` are set in Infisical `/hermes` and restart the pod:

```bash
kubectl -n hermes rollout restart deploy/hermes
```

## 3. Switching between Claude and Gemini

- **Web Dashboard:** open `https://hermes.<tailnet>.ts.net` → Config / Model selector.
- **Signal / Chat:** send `/model` to switch between Anthropic (`provider: anthropic`) and Gemini (`provider: gemini`).
- **CLI:** `kubectl -n hermes exec -it deploy/hermes -c hermes -- hermes model`

## 4. Testing the OpenAI-compatible API

```bash
curl https://hermes-api.<tailnet>.ts.net/v1/chat/completions \
  -H "Authorization: Bearer <API_SERVER_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"model":"hermes-agent","messages":[{"role":"user","content":"Hello!"}]}'
```
