#!/bin/sh
# Render the sing-box config from environment, then run:
#   sing-box (VLESS+WS) on 127.0.0.1:10000  — never exposed directly
#   Caddy on :$PORT                          — the public front door
# Required env: UUID (no default — fail fast if missing).
# Optional env: WS_PATH (default /ray), PORT (default 3000).
set -eu

if [ -z "${UUID:-}" ]; then
  echo "FATAL: UUID env var is required" >&2
  exit 1
fi
# A malformed UUID would make sing-box refuse to start while the decoy site
# keeps working — a very confusing failure. Fail fast with a clear message.
if ! printf '%s' "$UUID" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'; then
  echo "FATAL: UUID env var is not a valid UUID: ${UUID}" >&2
  exit 1
fi

WS_PATH="${WS_PATH:-/ray}"
case "$WS_PATH" in
  /*) ;;
  *) WS_PATH="/$WS_PATH" ;;
esac
WS_PATH=$(printf '%s' "$WS_PATH" | tr -cd 'A-Za-z0-9/._-')
[ -z "$WS_PATH" ] && WS_PATH="/ray"
if [ "$WS_PATH" = "/${UUID}" ]; then
  echo "WARN: WS_PATH equals /<UUID>; the subscription page will be shadowed by the WebSocket route. Use a different WS_PATH." >&2
fi
PORT="${PORT:-3000}"

# Cloudflare preferred entry. Only affects the generated client link:
# CFIP is the address the client connects to, while SNI/Host stay the app domain.
# Default saas.sin.fan; set CFIP to an empty string to disable it (direct host).
CFIP=$(printf '%s' "${CFIP-saas.sin.fan}" | tr -cd 'A-Za-z0-9.-')
CFPORT=$(printf '%s' "${CFPORT:-443}" | tr -cd '0-9')
[ -z "$CFPORT" ] && CFPORT="443"

# Subscription page path: the UUID itself is the suffix — it is already the
# node's key, so there is nothing extra to set or remember. Whoever opens
# https://<host>/<UUID> gets a page that assembles the full vless:// import
# link. (The full path is deliberately NOT printed in the boot log.)
SUB_PATH="/${UUID}"
export WS_PATH PORT SUB_PATH

# Optional single env var to relocate generated files on platforms with a
# read-only root filesystem (for example Deplexo):
#   DATA_DIR=/tmp  -> config at /tmp/sing-box/config.json, site at /tmp/site
if [ -n "${DATA_DIR:-}" ]; then
  DATA_DIR="${DATA_DIR%/}"
  CONFIG_DIR="${DATA_DIR}/sing-box"
  SITE_DIR="${DATA_DIR}/site"
else
  CONFIG_DIR="/etc/sing-box"
  SITE_DIR="/srv/site"
fi
export SITE_DIR

# When the site root is relocated (DATA_DIR), bring the decoy site along so
# "/" still serves the normal-looking page instead of a 404.
if [ "$SITE_DIR" != "/srv/site" ]; then
  mkdir -p "$SITE_DIR"
  cp -a /srv/site/. "$SITE_DIR"/
fi

mkdir -p "$CONFIG_DIR"
cat > "$CONFIG_DIR/config.json" <<EOF
{
  "log": { "level": "info", "timestamp": true },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "127.0.0.1",
      "listen_port": 10000,
      "tcp_fast_open": true,
      "users": [ { "uuid": "${UUID}" } ],
      "transport": { "type": "ws", "path": "${WS_PATH}", "early_data_header_name": "Sec-WebSocket-Protocol" }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct", "tcp_fast_open": true } ]
}
EOF

# Optional Cloudflare Argo tunnel (enabled by default).
#   ARGO=true                      enable Argo (default)
#   ARGO=false                     disable Argo, serve directly through the platform domain
#   ARGO_DOMAIN / ARGO_AUTH        fixed token tunnel (ARGO_DOMAIN is the public hostname)
#   ARGO=true without ARGO_AUTH    quick tunnel (random *.trycloudflare.com hostname)
ARGO_ON=$(printf '%s' "${ARGO:-true}" | tr 'A-Z' 'a-z')

echo "starting sing-box (loopback), ws path ${WS_PATH}"
sing-box run -c "$CONFIG_DIR/config.json" &
SB_PID=$!

ARGO_PID=""
LINK_HOST=""
case "$ARGO_ON" in
  true|1|yes)
    ARGO_DOMAIN=$(printf '%s' "${ARGO_DOMAIN:-}" | tr -cd 'A-Za-z0-9.-')
    ARGO_AUTH="${ARGO_AUTH:-}"
    if [ -n "$ARGO_AUTH" ]; then
      if [ -z "$ARGO_DOMAIN" ]; then
        echo "WARN: ARGO_AUTH set but ARGO_DOMAIN empty; subscription link will use the request host." >&2
      fi
      echo "starting cloudflared (token tunnel)"
      cloudflared tunnel --edge-ip-version auto --no-autoupdate --protocol http2 \
        run --token "$ARGO_AUTH" >/dev/null 2>&1 &
      ARGO_PID=$!
      LINK_HOST="$ARGO_DOMAIN"
    else
      ARGO_LOG="$CONFIG_DIR/argo.log"
      rm -f "$ARGO_LOG"
      echo "starting cloudflared (quick tunnel)"
      cloudflared tunnel --edge-ip-version auto --no-autoupdate --protocol http2 \
        --logfile "$ARGO_LOG" --loglevel info --url "http://127.0.0.1:${PORT}" >/dev/null 2>&1 &
      ARGO_PID=$!
      i=0
      while [ "$i" -lt 30 ]; do
        if [ -f "$ARGO_LOG" ]; then
          LINK_HOST=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" | head -n 1 | sed 's#https://##' || true)
          [ -n "$LINK_HOST" ] && break
        fi
        sleep 1
        i=$((i + 1))
      done
      if [ -n "$LINK_HOST" ]; then
        echo "argo quick tunnel host: ${LINK_HOST}"
      else
        echo "WARN: quick tunnel hostname not found; subscription link will use the request host." >&2
      fi
    fi
    ;;
esac

# Render the subscription page under the secret suffix (a plain static page,
# indistinguishable from a blog sub-page; it assembles the link in the
# browser from the baked-in host + UUID/WS path).
mkdir -p "${SITE_DIR}${SUB_PATH}"
sed -e "s/__UUID__/${UUID}/g" -e "s|__WS_PATH__|${WS_PATH}|g" \
  -e "s|__CFIP__|${CFIP}|g" -e "s|__CFPORT__|${CFPORT}|g" \
  -e "s|__LINK_HOST__|${LINK_HOST}|g" \
  /app/sub-template.html > "${SITE_DIR}${SUB_PATH}/index.html"

echo "starting caddy on :${PORT}, ws path ${WS_PATH}"
echo "subscription page ready (its path is /<your UUID>)"
trap 'kill $SB_PID 2>/dev/null || true; [ -n "$ARGO_PID" ] && kill "$ARGO_PID" 2>/dev/null || true' TERM INT EXIT
exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile
