#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# CAU HINH NGINX REVERSE PROXY + SSL CHO 9ROUTER (SSE STREAMING & WEBSOCKET)
# Chay tren VPS: sudo bash /var/www/MyProfileClone/9router/setup-nginx-9router.sh
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
PORT_DEFAULT="20128"

if [ -f "$ENV_FILE" ]; then
  ENV_PORT=$(grep -E '^NINE_ROUTER_PORT=' "$ENV_FILE" | tail -n 1 | cut -d'=' -f2- | tr -d '"\r ')
  if [ -n "${ENV_PORT:-}" ]; then
    PORT_DEFAULT="$ENV_PORT"
  fi
fi

if ! command -v nginx >/dev/null 2>&1; then
  echo "[ERR] Nginx chua duoc cai tren VPS. Cai bang: sudo apt update && sudo apt install -y nginx"
  exit 1
fi

read -rp "Nhap ten mien / subdomain cho 9Router (VD: router.datnguyentien.online): " DOMAIN
DOMAIN="$(echo "$DOMAIN" | tr -d ' \r')"
if [ -z "$DOMAIN" ]; then
  echo "[ERR] Vui long nhap ten mien hop le!"
  exit 1
fi

CONFIG_FILE="/etc/nginx/sites-available/9router"
cat > "$CONFIG_FILE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:$PORT_DEFAULT;
        proxy_http_version 1.1;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$http_connection;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        # Bat buoc cho AI LLM SSE streaming (/v1/chat/completions, /v1/messages)
        proxy_buffering off;
        proxy_cache off;
        chunked_transfer_encoding on;
        proxy_connect_timeout 60s;
        proxy_send_timeout 600s;
        proxy_read_timeout 600s;
    }
}
EOF

ln -sf "$CONFIG_FILE" /etc/nginx/sites-enabled/9router
nginx -t
systemctl reload nginx
echo "[OK] Da kich hoat Nginx cho http://$DOMAIN -> 127.0.0.1:$PORT_DEFAULT"

read -rp "Ban co muon cap chung chi SSL HTTPS (Certbot) cho $DOMAIN ngay khong? (y/n): " DO_SSL
if [ "$DO_SSL" = "y" ] || [ "$DO_SSL" = "Y" ]; then
  if ! command -v certbot >/dev/null 2>&1; then
    apt-get update && apt-get install -y certbot python3-certbot-nginx
  fi
  certbot --nginx -d "$DOMAIN" --redirect
  if [ -f "$ENV_FILE" ]; then
    sed -i "s|^AUTH_COOKIE_SECURE=.*|AUTH_COOKIE_SECURE=true|" "$ENV_FILE"
    sed -i "s|^BASE_URL=.*|BASE_URL=https://$DOMAIN|" "$ENV_FILE"
    sed -i "s|^NEXT_PUBLIC_BASE_URL=.*|NEXT_PUBLIC_BASE_URL=https://$DOMAIN|" "$ENV_FILE"
    echo "[OK] Da cap nhat BASE_URL=https://$DOMAIN va AUTH_COOKIE_SECURE=true trong $ENV_FILE"
    echo "[INFO] Hay khoi dong lai 9Router: bash $(dirname "$SCRIPT_DIR")/deploy.sh 9router restart"
  fi
fi
