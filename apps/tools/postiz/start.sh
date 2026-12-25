#!/bin/sh
# Adapts the image's nginx.conf to a tailnet hostname, then starts Postiz the
# way the image does. Edits the shipped file, so upstream changes are kept.
set -eu

conf=/etc/nginx/nginx.conf
host=${FRONTEND_URL#https://}

grep -q '^http {' "$conf" && grep -q 'listen 5000;' "$conf" || {
  echo "nginx.conf changed upstream, update start.sh" >&2
  exit 1
}

# Postiz scopes its cookies to the registrable domain, which it takes to be
# ts.net. That is a public suffix, so browsers drop the cookie and login fails.
#
# The local 443 listener lets Postiz fetch its own uploads by public URL. Pods
# can't reach the tailnet; hostAliases points the name at this listener.
sed -i \
  -e "s|^http {|http {\n    proxy_cookie_domain ts.net $host;\n    ssl_certificate /tls/tls.crt;\n    ssl_certificate_key /tls/tls.key;|" \
  -e 's|listen 5000;|listen 5000;\n        listen 127.0.0.1:443 ssl;|' \
  -e 's|X-Forwarded-Proto $scheme|X-Forwarded-Proto https|' \
  "$conf"

nginx -t
nginx
exec pnpm run pm2
