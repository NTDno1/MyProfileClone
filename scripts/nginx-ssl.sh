#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# MODULE 10: CAU HINH DOMAIN, NGINX & SSL THONG MINH CHO TUNG DU AN
# - Tu dong liet ke cac du an: datnguyentien (:3000), bio-link (:3005), 9router (:20128)
# - Kiem tra DNS truoc khi xin SSL
# - Phan biet ro Certbot HTTPS (DNS Only / Cloudflare Full) vs HTTP :80 (Cloudflare Flexible)
# - Tu dong dong bo BASE_URL & AUTH_COOKIE_SECURE cho 9router
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

get_current_nginx_domain() {
  local site="$1"
  local f="/etc/nginx/sites-available/${site}"
  if [ -f "$f" ]; then
    grep -E '^\s*server_name\s+' "$f" | head -n 1 | sed 's/.*server_name[[:space:]]*//;s/;.*//' | tr -s ' '
  else
    echo "<chua cau hinh>"
  fi
}

get_current_nginx_ssl_mode() {
  local site="$1"
  local f="/etc/nginx/sites-available/${site}"
  if [ ! -f "$f" ]; then
    echo "-"
  elif grep -q 'listen.*443.*ssl' "$f" 2>/dev/null; then
    if grep -q 'return 301 https://' "$f" 2>/dev/null; then
      echo "HTTPS (Certbot 443 + 301)"
    else
      echo "HTTPS (Certbot 443 / CF Safe)"
    fi
  else
    echo "HTTP (:80 / CF Flexible)"
  fi
}

sanitize_domain() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr -d ' \r\t' | sed -E 's|^https?://||I; s|/.*$||' | tr '[:upper:]' '[:lower:]')"
  printf '%s' "$raw"
}

is_valid_domain() {
  local d="$1"
  [[ "$d" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$ ]]
}

check_dns_record() {
  local domain="$1"
  local vps_ip="$2"
  local resolved=""

  if command -v dig >/dev/null 2>&1; then
    resolved="$(dig +short A "$domain" 2>/dev/null | grep -E '^[0-9]+\.' | tr '\n' ' ' | sed 's/ $//' || true)"
  elif command -v getent >/dev/null 2>&1; then
    resolved="$(getent ahostsv4 "$domain" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"
  fi

  if [ -z "$resolved" ]; then
    log_warn "DNS check '${domain}': Chua phan giai duoc ban ghi A (kiem tra lai DNS truoc khi xin Certbot)."
    return 1
  elif [ -n "$vps_ip" ] && echo " $resolved " | grep -q " $vps_ip "; then
    log_ok "DNS check '${domain}': Tro truc tiep ve IP VPS nay (${vps_ip})."
    return 0
  else
    log_warn "DNS check '${domain}': Dang tro ve IP [${resolved}] (khac IP VPS ${vps_ip})."
    log_warn "Phat hien dang di qua Proxy (VD: Cloudflare dam may cam):"
    echo "    - Chon muc 1 (Certbot HTTPS): script se tu dung --no-redirect (chay ca :80 & :443 SSL,"
    echo "      CHONG VONG LAP 301 cho ca Cloudflare Flexible lan Full/Full Strict)."
    echo "    - Chon muc 2 (HTTP :80): chi chay cong 80 cho Cloudflare Flexible."
    return 2
  fi
}

write_nginx_vhost() {
  local site_name="$1"
  local server_names="$2"
  local port="$3"
  local is_sse="${4:-0}"

  local avail="/etc/nginx/sites-available/${site_name}"
  local enabled="/etc/nginx/sites-enabled/${site_name}"
  local backup_file=""

  if [ -f "$avail" ]; then
    backup_file="$(mktemp)"
    cp -a "$avail" "$backup_file"
  fi

  if [ "$is_sse" = "1" ]; then
    cat <<EOF | run_root tee "$avail" >/dev/null
server {
    listen 80;
    listen [::]:80;
    server_name ${server_names};

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:${port};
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
  else
    cat <<EOF | run_root tee "$avail" >/dev/null
server {
    listen 80;
    listen [::]:80;
    server_name ${server_names};

    client_max_body_size 30M;

    location / {
        proxy_pass http://127.0.0.1:${port};
        proxy_http_version 1.1;

        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_cache_bypass \$http_upgrade;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_connect_timeout 60s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;
    }
}
EOF
  fi

  run_root ln -sf "$avail" "$enabled"
  if ! run_root nginx -t >/dev/null 2>&1; then
    log_err "Cau hinh Nginx bi loi cu phap! Dang khoi phuc ban cu..."
    if [ -n "$backup_file" ] && [ -f "$backup_file" ]; then
      run_root cp -a "$backup_file" "$avail"
      rm -f "$backup_file"
    else
      run_root rm -f "$enabled" "$avail"
    fi
    run_root nginx -t || true
    return 1
  fi

  [ -n "$backup_file" ] && rm -f "$backup_file"
  run_root systemctl reload nginx
  log_ok "Da kich hoat Nginx cho [${server_names}] -> 127.0.0.1:${port}"
}

sync_9router_domain_env() {
  local domain="$1"
  local use_https="$2" # 1 or 0
  if [ ! -f "$NINE_ROUTER_ENV" ]; then
    log_warn "Chua co $NINE_ROUTER_ENV (ban se thay cau hinh BASE_URL sau khi khoi tao 9Router)."
    return 0
  fi

  local scheme="http"
  local cookie_secure="false"
  if [ "$use_https" = "1" ]; then
    scheme="https"
    cookie_secure="true"
  fi

  upsert_env_file "$NINE_ROUTER_ENV" "BASE_URL" "${scheme}://${domain}"
  upsert_env_file "$NINE_ROUTER_ENV" "NEXT_PUBLIC_BASE_URL" "${scheme}://${domain}"
  upsert_env_file "$NINE_ROUTER_ENV" "AUTH_COOKIE_SECURE" "${cookie_secure}"
  log_ok "Da dong bo 9router/.env: BASE_URL=${scheme}://${domain}, AUTH_COOKIE_SECURE=${cookie_secure}"

  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    read -rp "  -> Khoi dong lai container 9router ngay de ap dung ten mien moi? (y/n): " rs_9r
    if [[ "$rs_9r" =~ ^[Yy]$ ]]; then
      bash "$REPO_DIR/deploy.sh" 9router restart
    fi
  fi
}

configure_single_project_nginx() {
  local project_key="$1"
  local label="$2"
  local site_name="$3"
  local port="$4"
  local is_sse="${5:-0}"

  if ! command -v nginx >/dev/null 2>&1; then
    log_err "Nginx chua duoc cai dat! Hay chay muc 7 (Cai dat moi truong VPS) truoc."
    return 1
  fi

  echo ""
  echo "------------------------------------------------------------------"
  log_info "CAU HINH DOMAIN & SSL CHO: ${label} (port noi bo ${port})"
  echo "  Domain hien tai: $(get_current_nginx_domain "$site_name") [$(get_current_nginx_ssl_mode "$site_name")]"
  echo "------------------------------------------------------------------"

  local primary_domain=""
  while true; do
    read -rp "  -> Nhap ten mien chinh (VD: test1.datnguyentien.online, go 'skip' de bo qua): " raw_dom
    raw_dom="${raw_dom%$'\r'}"
    if [ "$raw_dom" = "skip" ] || [ "$raw_dom" = "SKIP" ]; then
      log_warn "Da bo qua cau hinh domain cho ${label}."
      return 0
    fi
    primary_domain="$(sanitize_domain "$raw_dom")"
    if is_valid_domain "$primary_domain"; then
      break
    fi
    log_warn "Ten mien khong hop le: '${raw_dom}'. Vui long nhap lai (VD: example.com hoac sub.example.com)."
  done

  local server_names="$primary_domain"
  local certbot_domains=("-d" "$primary_domain")

  # Only suggest www. when domain looks like apex (1 dot, e.g. na2hand.com), still allow user choice
  local dot_count
  dot_count="$(printf '%s' "$primary_domain" | awk -F'.' '{print NF-1}')"
  if [ "$dot_count" -eq 1 ]; then
    read -rp "  -> Co them ten mien phu 'www.${primary_domain}' khong? (y/n): " add_www
    if [[ "$add_www" =~ ^[Yy]$ ]]; then
      server_names="${primary_domain} www.${primary_domain}"
      certbot_domains+=("-d" "www.${primary_domain}")
    fi
  fi

  local vps_ip dns_status=0
  vps_ip="$(get_public_ip)"
  check_dns_record "$primary_domain" "$vps_ip" || dns_status=$?

  write_nginx_vhost "$site_name" "$server_names" "$port" "$is_sse"

  echo ""
  echo "  Chon che do SSL / HTTPS cho ${primary_domain}:"
  if [ "$dns_status" -eq 2 ]; then
    echo "    1) Cap SSL HTTPS bang Certbot (tu dong --no-redirect: an toan ca CF Flexible & Full/Strict)"
  else
    echo "    1) Cap SSL HTTPS tu dong bang Certbot + Redirect 301 (DNS Only / Truc tiep)"
  fi
  echo "    2) Chi chay HTTP cong 80, KHONG redirect 301 (Cloudflare Proxied che do Flexible)"
  echo "    3) Giu HTTP cong 80 (chua bat SSL luc nay)"
  read -rp "  -> Lua chon (1 / 2 / 3): " ssl_mode

  local is_https_public="0"
  case "$ssl_mode" in
    1)
      if ! command -v certbot >/dev/null 2>&1; then
        log_info "Dang cai dat certbot & python3-certbot-nginx..."
        export DEBIAN_FRONTEND=noninteractive
        run_root apt-get update -y && run_root apt-get install -y certbot python3-certbot-nginx
      fi
      read -rp "  -> Nhap email nhan canh bao het han SSL (de trong de dang ky khong can email): " cb_email
      cb_email="$(printf '%s' "$cb_email" | tr -d ' \r')"
      local email_args=()
      if [ -n "$cb_email" ]; then
        email_args=("--email" "$cb_email")
      else
        email_args=("--register-unsafely-without-email")
      fi

      local redirect_flag="--redirect"
      if [ "$dns_status" -eq 2 ]; then
        redirect_flag="--no-redirect"
        log_info "Phat hien Cloudflare Proxy -> su dung '--no-redirect' (mo ca :80 va :443 SSL, chong vong lap 301)."
      fi

      local cert_exists_args=()
      if [ -d "/etc/letsencrypt/live/${primary_domain}" ]; then
        cert_exists_args=("--keep-until-expiring" "--reinstall")
        log_info "Da co chung chi SSL hop le cho ${primary_domain} -> dang gan lai vao Nginx (${redirect_flag})..."
      else
        log_info "Dang xin chung chi SSL Let's Encrypt cho ${server_names} (${redirect_flag})..."
      fi

      if run_root certbot --nginx --non-interactive --agree-tos "${cert_exists_args[@]}" "${email_args[@]}" "${certbot_domains[@]}" "${redirect_flag}"; then
        log_ok "Cap / gan chung chi SSL HTTPS thanh cong cho https://${primary_domain}!"
        run_root systemctl enable certbot.timer >/dev/null 2>&1 || true
        run_root systemctl start certbot.timer >/dev/null 2>&1 || true
        is_https_public="1"
      else
        log_err "Certbot khong the cap SSL (co the do Cloudflare chan challenge hoac DNS chua tro ve VPS)."
        log_warn "Nginx van dang hoat dong o HTTP cong 80 cho ${primary_domain}."
      fi
      ;;
    2)
      log_ok "Da giu HTTP cong 80 (khong ep redirect 301) -- tuong thich 100% Cloudflare Flexible HTTPS."
      is_https_public="1"
      ;;
    *)
      log_ok "Da giu HTTP cong 80 cho http://${primary_domain}."
      is_https_public="0"
      ;;
  esac

  if [ "$project_key" = "9router" ]; then
    sync_9router_domain_env "$primary_domain" "$is_https_public"
  fi
}

show_nginx_summary() {
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|             DANH SACH DOMAIN NGINX & TRANG THAI SSL              |"
  echo "+------------------------------------------------------------------+"
  printf "  %-22s | %-28s | %s\n" "DU AN (PORT)" "DOMAIN HIEN TAI" "CHE DO SSL"
  echo "  -----------------------+------------------------------+--------------------"
  printf "  %-22s | %-28s | %s\n" "datnguyentien (:3000)" "$(get_current_nginx_domain portfolio)" "$(get_current_nginx_ssl_mode portfolio)"
  printf "  %-22s | %-28s | %s\n" "bio-link      (:3005)" "$(get_current_nginx_domain na2hand)" "$(get_current_nginx_ssl_mode na2hand)"
  printf "  %-22s | %-28s | %s\n" "9router       (:20128)" "$(get_current_nginx_domain 9router)" "$(get_current_nginx_ssl_mode 9router)"
  echo "+------------------------------------------------------------------+"
  if command -v certbot >/dev/null 2>&1; then
    echo "  Trang thai auto-renew Certbot: $(systemctl is-active certbot.timer 2>/dev/null || echo 'inactive')"
  fi
}

manage_nginx_ssl_menu() {
  local sub="${1:-}"
  local r9_port
  r9_port="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_PORT" "20128")"

  if [ -z "$sub" ]; then
    show_nginx_summary
    echo "|  1) Cau hinh domain cho datnguyentien (pofology :3000)           |"
    echo "|  2) Cau hinh domain cho bio-link      (na2hand  :3005)           |"
    echo "|  3) Cau hinh domain cho 9router       (AI GW    :${r9_port})          |"
    echo "|  4) Cau hinh lan luot TAT CA cac du an                           |"
    echo "|  5) Xem lai danh sach domain & test cau hinh Nginx (nginx -t)    |"
    echo "|  0) Quay lai / Thoat                                             |"
    echo "+------------------------------------------------------------------+"
    read -rp "-> Chon du an can gan domain (1-5 / 0): " sub
  fi

  case "$sub" in
    1|pofology|datnguyentien)
      configure_single_project_nginx "pofology" "datnguyentien (pofology)" "portfolio" "3000" "0"
      ;;
    2|bio-link|biolink|na2hand)
      configure_single_project_nginx "bio-link" "bio-link (na2hand)" "na2hand" "3005" "0"
      ;;
    3|9router)
      configure_single_project_nginx "9router" "9router AI Gateway" "9router" "$r9_port" "1"
      ;;
    4|all)
      configure_single_project_nginx "pofology" "datnguyentien (pofology)" "portfolio" "3000" "0"
      configure_single_project_nginx "bio-link" "bio-link (na2hand)" "na2hand" "3005" "0"
      configure_single_project_nginx "9router" "9router AI Gateway" "9router" "$r9_port" "1"
      show_nginx_summary
      ;;
    5|status|list)
      show_nginx_summary
      if command -v nginx >/dev/null 2>&1; then
        run_root nginx -t
      fi
      ;;
    0|exit|quit)
      log_info "Da thoat cau hinh Nginx & SSL."
      ;;
    *)
      log_err "Lua chon khong hop le: '$sub'"
      return 1
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  manage_nginx_ssl_menu "$@"
fi
