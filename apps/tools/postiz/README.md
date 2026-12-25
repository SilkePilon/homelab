# Postiz

[Postiz](https://github.com/gitroomhq/postiz-app) schedules posts to social
media. Public through the Cloudflare tunnel: <https://postiz.silkepilon.dev>.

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

## Uploads

Cloudflare refuses requests over 100 MB, so larger videos can't be uploaded.
Uploads are public by URL, because platforms such as Instagram and TikTok
download the media themselves.

## MCP server

`https://postiz.silkepilon.dev/api/mcp`, with `Authorization: Bearer <API key>`.
The key is in Postiz under Settings.

## Differences from upstream's compose

- No Elasticsearch. Temporal searches in Postgres (`temporal.yaml`).
- `start.sh` patches nginx, so the login cookie stays on this hostname instead
  of going to every `silkepilon.dev` site.
