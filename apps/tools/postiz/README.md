# Postiz

[Postiz](https://github.com/gitroomhq/postiz-app) schedules posts to social
media. Tailnet only: <https://postiz.tailac6043.ts.net>.

## Secrets

Infisical `homelab` / `prod`, folder `/postiz`:

| Key | Value |
| --- | --- |
| `POSTGRES_PASSWORD` | `openssl rand -hex 24`. Hex only, it goes into a URL. Postgres reads it on first start only |
| `JWT_SECRET` | `openssl rand -hex 32` |
| `ENCRYPTION_KEY` | `openssl rand -base64 32`. Encrypts the social account tokens: lose it and every channel has to be connected again |

Every key in the folder becomes an environment variable, so platform keys go
there too, under the names in the
[Postiz docs](https://docs.postiz.com/configuration/reference) (`X_API_KEY`,
`LINKEDIN_CLIENT_ID`, ...). Then load them:

```bash
kubectl -n postiz annotate externalsecret postiz-secret force-sync="$(date +%s)" --overwrite
kubectl -n postiz rollout restart deploy/postiz
```

## First login

The first account signs up at `/auth` and becomes the owner. Registration is
closed after that.

## Limits of tailnet only

- OAuth logins work, because the redirect happens in your own browser.
- Some platforms download the media from a URL themselves and can't reach
  uploads here: Instagram, Threads, Pinterest, Facebook videos and TikTok
  photos. Move uploads to Cloudflare R2 for those (`STORAGE_PROVIDER:
  cloudflare` plus the `CLOUDFLARE_*` keys).
- Webhooks from platforms can't reach Postiz.

## Differences from upstream's compose

- No Elasticsearch. Temporal searches in Postgres (`temporal.yaml`).
- `start.sh` patches nginx: cookies get the full hostname, and a listener
  inside the pod lets Postiz read its own uploads.
