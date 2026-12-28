# kener

Public status page on <https://status.silkepilon.dev>, running
[Kener](https://kener.ing). It checks every site and tool once a minute
through its public address, so a check covers Cloudflare, the tunnel, Traefik
and the app itself. Two failed checks in a row count as down.

It runs inside the cluster: when the whole homelab is offline, so is this page.

## First-time setup

> [!WARNING]
> Kener lets the first visitor create the admin account. On an empty
> `kener-data` volume, take `ingress.yaml` out of `kustomization.yaml` until
> the sync job has claimed it.

1. In Infisical (`homelab` / `prod`), add the folder `/kener` with:

   | Key | Value |
   | --- | --- |
   | `KENER_SECRET_KEY` | `openssl rand -hex 32` |
   | `ADMIN_EMAIL` | your email address |
   | `ADMIN_PASSWORD` | at least 8 characters, with upper case, lower case and a digit |

2. Merge without `ingress.yaml`. Wait until the `kener` app in Argo CD is **Synced** and **Healthy**
   and its last sync **Succeeded**. That includes the `kener-sync` job.
3. Put `ingress.yaml` back in `kustomization.yaml` and merge.
4. In Cloudflare Zero Trust, add the tunnel's public hostname
   `status.silkepilon.dev` → `http://traefik.kube-system.svc.cluster.local:80`.

## Change it

| What | Where |
| --- | --- |
| Sites, descriptions, groups and their order | `config/monitors.json` |
| Icons | `icons/`, listed in `kustomization.yaml` |
| Name, colors, theme, footer, history length | `config/site.json` ([keys](https://kener.ing/docs/v4/setup/site-configuration)) |
| Styling | `config/custom.css` |
| Incidents, maintenance, notifications | <https://status.silkepilon.dev/account/signin> |

Push, and `sync-job.yaml` applies `config/` after the Argo CD sync. Git wins:
the job overwrites changes made in the admin UI to anything that is in
`config/`. Everything else in the UI is left alone.

An entry with `members` instead of `url` is a group: one row with a button that
shows its members. It turns yellow when some members are down, and red when all
are.

To remove a site, move its `tag` from `monitors` to `remove`. That **deletes
its history** too. Only dropping it from `monitors` hides it from the page, but
Kener keeps checking it.

## Good to know

- **Images:** use a path (`/icons/...`) or an `https://` URL. An inline `data:`
  image as favicon or logo breaks the Site Configurations page.
- **Password:** the job signs in with `ADMIN_PASSWORD`. After changing it in
  Kener, change it in Infisical too, or the next sync fails.
- **`KENER_SECRET_KEY`:** changing it signs everyone out, nothing else is lost.
- **Data:** history and incidents are in SQLite on the `kener-data` volume.
  Redis only holds the check queue. It runs in the Kener pod on purpose, see
  `deployment.yaml`.
