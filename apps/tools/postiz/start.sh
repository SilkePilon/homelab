#!/bin/sh
# Patches the image's nginx.conf, then starts Postiz the way the image does.
# Edits the shipped file, so upstream changes are kept.
set -eu

conf=/etc/nginx/nginx.conf
host=${FRONTEND_URL#https://}

grep -q '^http {' "$conf" || {
  echo "nginx.conf changed upstream, update start.sh" >&2
  exit 1
}

# Postiz sets its login cookie for all of silkepilon.dev. Keep it on this host,
# so the other sites there never receive it.
# TLS ends at Cloudflare, so nginx sees http; Postiz has to hear https.
sed -i \
  -e "s|^http {|http {\n    proxy_cookie_domain ${host#*.} $host;|" \
  -e 's|X-Forwarded-Proto $scheme|X-Forwarded-Proto https|' \
  "$conf"

nginx -t
nginx
exec pnpm run pm2
