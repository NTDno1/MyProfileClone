#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# TRINH QUAN LY BUILD, DEPLOY & MIGRATION VPS ALL-IN-ONE (PURE ASCII, LF)
# Ho tro:
#   1) Build & chay CA 2 DU AN web (datnguyentien + bio-link + file-storage)
#   2) Chi build du an datnguyentien (pofology :3000)
#   3) Chi build du an bio-link      (na2hand  :3005)
#   4) Don dep file rac & toi uu dung luong o cung VPS
#   5) Quan ly 9Router AI Gateway (Start/Stop/Restart/Update/Backup/Restore)
#   6) Keo code & cap nhat deploy.sh moi nhat tu GitHub (git pull)
#   7) Cai dat day du moi truong VPS moi (Docker/Nginx/Certbot/Swap/UFW/TZ)
#   8) Cai dat & Quan ly MongoDB Docker (mount ra ngoai, AVX check, backup)
#   9) Cau hinh Database, Tai khoan Admin & tu dong Seed Master Data
#  10) Cau hinh Domain, Nginx & SSL thong minh cho tung du an
#  11) Sao luu & Khoi phuc toan bo he thong de chuyen server (All-in-One)
#  12) Wizard: Cai dat VPS moi tu A-Z (tu dong huong dan tung buoc)
#
# Quick CLI usage:
#   deploy                          -> Menu tuong tac (1-12 / 0)
#   deploy 1..12                    -> Chay nhanh muc tuong ung
#   deploy 9router <start|stop|restart|update|status|logs|backup|restore>
#   deploy mongo   <start|stop|restart|reconfigure|status|logs|create-user|backup|restore|navicat>
#   deploy db      <all|pofology|bio-link|storage-key|seed>
#   deploy nginx   <pofology|bio-link|9router|all|status>
#   deploy backup  <backup|restore|list>
#   deploy wizard                   -> Chay Wizard cai dat VPS moi tu A-Z
# ==============================================================================

SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
REPO_DIR="$(cd "$(dirname "$SELF_PATH")" && pwd)"
export REPO_DIR

# Load shared helpers & modular scripts
# shellcheck source=scripts/common.sh
source "$REPO_DIR/scripts/common.sh"
# shellcheck source=scripts/bootstrap.sh
source "$REPO_DIR/scripts/bootstrap.sh"
# shellcheck source=scripts/mongo-manager.sh
source "$REPO_DIR/scripts/mongo-manager.sh"
# shellcheck source=scripts/db-config.sh
source "$REPO_DIR/scripts/db-config.sh"
# shellcheck source=scripts/nginx-ssl.sh
source "$REPO_DIR/scripts/nginx-ssl.sh"
# shellcheck source=scripts/full-backup.sh
source "$REPO_DIR/scripts/full-backup.sh"

# ------------------------------------------------------------------------------
# Step 1: Safely pull latest code from GitHub (current branch, preserves data)
# ------------------------------------------------------------------------------
pull_latest_code() {
  local cur_branch
  cur_branch="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")"
  log_info "Dang cap nhat ma nguon moi nhat tu GitHub (nhanh ${cur_branch})..."
  cd "$REPO_DIR"
  mkdir -p "$BACKUP_TMP_DIR"

  for f in config.json auth.json mongo-settings.json shop-store.json analytics-logs.json; do
    if [ -f "$BIOLINK_DATA_DIR/$f" ]; then
      cp -f "$BIOLINK_DATA_DIR/$f" "$BACKUP_TMP_DIR/$f"
    fi
  done

  git checkout -- bio-link/data/config.json 2>/dev/null || true
  git pull origin "$cur_branch"

  mkdir -p "$BIOLINK_DATA_DIR" "$BIOLINK_UPLOADS_DIR"
  for f in config.json auth.json mongo-settings.json shop-store.json analytics-logs.json; do
    if [ -f "$BACKUP_TMP_DIR/$f" ]; then
      cp -f "$BACKUP_TMP_DIR/$f" "$BIOLINK_DATA_DIR/$f"
    fi
  done

  install_global_shortcut
  log_ok "Da keo ma nguon moi nhat tu nhanh '${cur_branch}' thanh cong!"
}

# ------------------------------------------------------------------------------
# Step 2: Ensure Docker network `profile-net` & `file-storage` container
# ------------------------------------------------------------------------------
ensure_infra_and_storage() {
  ensure_docker_available
  ensure_storage_api_key
  docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  if [ ! -d "$STORAGE_DIR/bio-link" ] || [ ! -d "$STORAGE_DIR/pofology" ]; then
    if [ -f "$REPO_DIR/file-storage/migrate-existing-files.sh" ]; then
      log_info "Khoi tao & dong bo file hien co sang kho luu tru tap trung..."
      bash "$REPO_DIR/file-storage/migrate-existing-files.sh"
    fi
  fi

  local need_recreate=0
  if docker ps -a --format '{{.Names}}' | grep -q '^file-storage$'; then
    local running_key
    running_key="$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' file-storage 2>/dev/null | grep '^STORAGE_API_KEY=' | cut -d'=' -f2- || true)"
    if [ "$running_key" != "$STORAGE_API_KEY" ]; then
      log_info "Phat hien STORAGE_API_KEY thay doi -> dang cap nhat container 'file-storage'..."
      need_recreate=1
    fi
  else
    need_recreate=1
  fi

  if [ "$need_recreate" = "0" ] && docker ps --format '{{.Names}}' | grep -q '^file-storage$'; then
    docker network connect "$NETWORK_NAME" file-storage >/dev/null 2>&1 || true
    log_ok "Container 'file-storage' dang hoat dong tot (port 3010)."
  elif [ "$need_recreate" = "0" ] && docker ps -a --format '{{.Names}}' | grep -q '^file-storage$'; then
    log_info "Dang bat lai container 'file-storage'..."
    docker start file-storage >/dev/null
    docker network connect "$NETWORK_NAME" file-storage >/dev/null 2>&1 || true
    log_ok "Da bat lai 'file-storage' (port 3010)."
  else
    log_info "Dang build & khoi chay container 'file-storage' (~15MB RAM)..."
    cd "$REPO_DIR/file-storage"
    docker build -t file-storage:latest .
    docker rm -f file-storage >/dev/null 2>&1 || true
    mkdir -p "$STORAGE_DIR"
    docker run -d \
      --name file-storage \
      --restart unless-stopped \
      --network "$NETWORK_NAME" \
      --memory 32m \
      -p 127.0.0.1:3010:3010 \
      -v "$STORAGE_DIR:/storage" \
      -e "STORAGE_API_KEY=${STORAGE_API_KEY}" \
      file-storage:latest >/dev/null
    log_ok "Da khoi chay 'file-storage' tai 127.0.0.1:3010."
  fi
}

# ------------------------------------------------------------------------------
# Project: datnguyentien (pofology -> container `portfolio`, port 3000)
# ------------------------------------------------------------------------------
deploy_datnguyentien() {
  ensure_docker_available
  ensure_storage_api_key

  if [ ! -f "$POFOLOGY_ENV" ]; then
    log_warn "Chua co file cau hinh $POFOLOGY_ENV (DB & tai khoan Admin cho datnguyentien)."
    read -rp "-> Ban co muon cau hinh DB & Admin cho datnguyentien ngay bay gio khong? (y/n): " cfg_now
    if [[ "$cfg_now" =~ ^[Yy]$ ]]; then
      configure_pofology_db_and_auth
    fi
  fi

  echo ""
  echo "=================================================================="
  log_info "BAT DAU BUILD DU AN: datnguyentien (pofology :3000)"
  echo "=================================================================="
  cd "$REPO_DIR/pofology"
  mkdir -p "$POFOLOGY_DATA_DIR"
  run_root chown -R 1000:1000 "$POFOLOGY_DATA_DIR" 2>/dev/null || chmod 775 "$POFOLOGY_DATA_DIR" 2>/dev/null || true

  docker build -t portfolio:latest .

  local env_args=()
  [ -f "$POFOLOGY_ENV" ] && env_args=("--env-file" "$POFOLOGY_ENV")

  docker rm -f portfolio >/dev/null 2>&1 || true
  docker run -d \
    --name portfolio \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    -p 127.0.0.1:3000:3000 \
    -v "$POFOLOGY_DATA_DIR:/app/data" \
    "${env_args[@]}" \
    -e "FILE_SERVER_URL=http://file-storage:3010" \
    -e "STORAGE_API_KEY=${STORAGE_API_KEY}" \
    portfolio:latest >/dev/null

  wait_for_http "datnguyentien (portfolio)" "http://127.0.0.1:3000" 30 || true
}

# ------------------------------------------------------------------------------
# Project: bio-link / na2hand (bio-link -> container `bio-link`, port 3005)
# ------------------------------------------------------------------------------
deploy_biolink() {
  ensure_docker_available
  ensure_storage_api_key

  if [ ! -f "$BIOLINK_ENV" ]; then
    log_warn "Chua co file cau hinh $BIOLINK_ENV (DB & tai khoan Admin cho bio-link)."
    read -rp "-> Ban co muon cau hinh DB & Admin cho bio-link ngay bay gio khong? (y/n): " cfg_now
    if [[ "$cfg_now" =~ ^[Yy]$ ]]; then
      configure_biolink_db_and_auth
    fi
  fi

  echo ""
  echo "=================================================================="
  log_info "BAT DAU BUILD DU AN: bio-link & Shop (na2hand :3005)"
  echo "=================================================================="
  cd "$REPO_DIR/bio-link"
  mkdir -p "$BIOLINK_DATA_DIR" "$BIOLINK_UPLOADS_DIR"

  docker build -t bio-link:latest .

  local env_args=()
  [ -f "$BIOLINK_ENV" ] && env_args=("--env-file" "$BIOLINK_ENV")

  docker rm -f bio-link >/dev/null 2>&1 || true
  docker run -d \
    --name bio-link \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    -p 127.0.0.1:3005:3005 \
    -v "$BIOLINK_DATA_DIR:/app/data" \
    -v "$BIOLINK_UPLOADS_DIR:/app/uploads" \
    "${env_args[@]}" \
    -e "FILE_SERVER_URL=http://file-storage:3010" \
    -e "STORAGE_API_KEY=${STORAGE_API_KEY}" \
    bio-link:latest >/dev/null

  wait_for_http "bio-link (na2hand)" "http://127.0.0.1:3005" 25 || true
}

# ------------------------------------------------------------------------------
# 9ROUTER AI GATEWAY MANAGER (USER-ENTERED INITIAL_PASSWORD - NEVER AUTO-SET!)
# ------------------------------------------------------------------------------
ensure_9router_env() {
  mkdir -p "$NINE_ROUTER_DATA_DIR" "$NINE_ROUTER_BACKUP_DIR"

  if [ ! -f "$NINE_ROUTER_ENV" ]; then
    echo ""
    echo "+------------------------------------------------------------------+"
    echo "|         CAU HINH LAN DAU 9ROUTER (NGUOI DUNG TU DAT MAT KHAU)    |"
    echo "+------------------------------------------------------------------+"
    local init_pass jwt_secret api_key_secret machine_salt
    prompt_secret_confirm init_pass "Mat khau dang nhap 9Router (INITIAL_PASSWORD)" ""
    prompt_crypto_secret jwt_secret "JWT_SECRET (9Router)" "" 32
    prompt_crypto_secret api_key_secret "API_KEY_SECRET (9Router)" "" 32
    prompt_crypto_secret machine_salt "MACHINE_ID_SALT (9Router)" "" 16

    local ram_mb mem_limit="512m"
    ram_mb="$(get_total_ram_mb)"
    if [ "$ram_mb" -le 1200 ]; then
      mem_limit="384m"
    fi

    if [ -f "$NINE_ROUTER_ENV_EXAMPLE" ]; then
      cp "$NINE_ROUTER_ENV_EXAMPLE" "$NINE_ROUTER_ENV"
    else
      cat > "$NINE_ROUTER_ENV" <<'EOF'
NINE_ROUTER_IMAGE=decolua/9router:latest
NINE_ROUTER_BIND_HOST=127.0.0.1
NINE_ROUTER_PORT=20128
NINE_ROUTER_MEMORY=512m
NODE_ENV=production
PORT=20128
HOSTNAME=0.0.0.0
DATA_DIR=/app/data
REQUIRE_API_KEY=true
AUTH_COOKIE_SECURE=false
BASE_URL=http://localhost:20128
NEXT_PUBLIC_BASE_URL=http://localhost:20128
EOF
    fi

    upsert_env_file "$NINE_ROUTER_ENV" "NINE_ROUTER_MEMORY" "$mem_limit"
    upsert_env_file "$NINE_ROUTER_ENV" "JWT_SECRET" "$jwt_secret"
    upsert_env_file "$NINE_ROUTER_ENV" "API_KEY_SECRET" "$api_key_secret"
    upsert_env_file "$NINE_ROUTER_ENV" "MACHINE_ID_SALT" "$machine_salt"
    upsert_env_file "$NINE_ROUTER_ENV" "INITIAL_PASSWORD" "$init_pass"
    chmod 600 "$NINE_ROUTER_ENV"
    log_ok "Da tao $NINE_ROUTER_ENV (chmod 600) voi mat khau do ban tu dat."
  fi
}

run_9router_container() {
  local force_pull="${1:-0}"
  ensure_docker_available
  ensure_9router_env
  docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  local img bind_host host_port app_port mem_limit
  img="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_IMAGE" "decolua/9router:latest")"
  bind_host="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_BIND_HOST" "127.0.0.1")"
  host_port="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_PORT" "20128")"
  app_port="$(read_env_val "$NINE_ROUTER_ENV" "PORT" "20128")"
  mem_limit="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_MEMORY" "512m")"

  if [ "$force_pull" = "1" ] || ! docker image inspect "$img" >/dev/null 2>&1; then
    log_info "Dang keo Docker image '$img'..."
    docker pull "$img"
  fi

  docker rm -f "$NINE_ROUTER_CONTAINER" >/dev/null 2>&1 || true
  docker run -d \
    --name "$NINE_ROUTER_CONTAINER" \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    --memory "$mem_limit" \
    --label keep=true \
    --label managed-by=myprofile-deploy \
    -p "${bind_host}:${host_port}:${app_port}" \
    -v "$NINE_ROUTER_DATA_DIR:/app/data" \
    --env-file "$NINE_ROUTER_ENV" \
    "$img" >/dev/null

  wait_for_http "9router" "http://127.0.0.1:${host_port}" 30 || true
  log_ok "9Router dang lang nghe tai ${bind_host}:${host_port} (RAM limit: ${mem_limit})."
}

start_9router() {
  echo ""
  echo "=================================================================="
  log_info "KHOI CHAY CONTAINER: 9Router AI Gateway"
  echo "=================================================================="
  ensure_docker_available
  ensure_9router_env
  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    log_ok "Container '9router' dang chay san roi! (Dung 'restart' neu vua sua .env)"
    status_9router
    return 0
  elif docker ps -a --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    local host_port
    host_port="$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_PORT" "20128")"
    log_info "Dang bat lai container '9router' dang tam dung..."
    docker start "$NINE_ROUTER_CONTAINER" >/dev/null
    docker network connect "$NETWORK_NAME" "$NINE_ROUTER_CONTAINER" >/dev/null 2>&1 || true
    wait_for_http "9router" "http://127.0.0.1:${host_port}" 25 || true
  else
    run_9router_container 0
  fi
}

stop_9router() {
  echo ""
  ensure_docker_available
  log_info "Dang tat chu dong container '9router' (giu nguyen 100% data & .env)..."
  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
    log_ok "Da tat '9router'. Bat lai bat ky luc nao bang: deploy 9router start"
  elif docker ps -a --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    log_warn "Container '9router' hien da o trang thai tat."
  else
    log_warn "Chua tim thay container '9router' tren may chu."
  fi
}

restart_9router() {
  echo ""
  log_info "Dang khoi dong lai container '9router' (nap lai cau hinh tu 9router/.env)..."
  run_9router_container 0
}

update_9router() {
  echo ""
  log_info "Dang cap nhat image 9Router moi nhat (giu nguyen 100% data & .env)..."
  run_9router_container 1
  docker image prune -f >/dev/null 2>&1 || true
}

status_9router() {
  echo ""
  echo "=================================================================="
  echo -e "TRANG THAI 9ROUTER: $(container_state_label "$NINE_ROUTER_CONTAINER")"
  echo "=================================================================="
  if command -v docker >/dev/null 2>&1 && docker ps -a --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker ps -a --filter "name=^/${NINE_ROUTER_CONTAINER}$" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
  fi
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    echo ""
    docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}" "$NINE_ROUTER_CONTAINER"
    echo ""
    log_info "20 dong log gan nhat cua 9router:"
    docker logs --tail 20 "$NINE_ROUTER_CONTAINER" 2>&1 || true
  fi
  if [ -d "$NINE_ROUTER_DATA_DIR" ]; then
    echo ""
    log_info "Dung luong du lieu ($NINE_ROUTER_DATA_DIR): $(du -sh "$NINE_ROUTER_DATA_DIR" 2>/dev/null | awk '{print $1}')"
  fi
}

logs_9router() {
  ensure_docker_available
  if ! docker ps -a --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    log_err "Container '9router' chua ton tai."
    return 1
  fi
  log_info "Dang mo log truc tiep cua 9router (nhan Ctrl+C de thoat)..."
  docker logs -f --tail 80 "$NINE_ROUTER_CONTAINER"
}

backup_9router() {
  echo ""
  echo "=================================================================="
  log_info "SAO LUU TRON BO 9ROUTER (DATA + .ENV + NGINX NEU CO)"
  echo "=================================================================="
  if [ ! -d "$NINE_ROUTER_DATA_DIR" ] && [ ! -f "$NINE_ROUTER_ENV" ]; then
    log_err "Chua co du lieu 9router tai $NINE_ROUTER_DIR de sao luu!"
    return 1
  fi

  mkdir -p "$NINE_ROUTER_BACKUP_DIR"
  local ts archive_path stage_dir was_running=0
  ts="$(date +%Y%m%d-%H%M%S)"
  archive_path="$NINE_ROUTER_BACKUP_DIR/9router-backup-${ts}.tar.gz"
  stage_dir="$(mktemp -d /tmp/9router-backup-XXXXXX)"

  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    was_running=1
    log_info "Tam dung nhe 9router (~2 giay) de dam bao file SQLite toan ven khi nen..."
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
  fi

  mkdir -p "$stage_dir/data"
  [ -d "$NINE_ROUTER_DATA_DIR" ] && cp -a "$NINE_ROUTER_DATA_DIR/." "$stage_dir/data/"
  [ -f "$NINE_ROUTER_ENV" ] && cp -a "$NINE_ROUTER_ENV" "$stage_dir/.env"
  [ -f "/etc/nginx/sites-available/9router" ] && cp -a "/etc/nginx/sites-available/9router" "$stage_dir/nginx-9router.conf" 2>/dev/null || true

  cat > "$stage_dir/backup-meta.txt" <<EOF
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
hostname=$(hostname 2>/dev/null || echo unknown)
image=$(read_env_val "$NINE_ROUTER_ENV" "NINE_ROUTER_IMAGE" "decolua/9router:latest")
EOF

  tar -czf "$archive_path" -C "$stage_dir" .
  chmod 600 "$archive_path"
  rm -rf "$stage_dir"

  if [ "$was_running" = "1" ]; then
    log_info "Dang bat lai container '9router'..."
    docker start "$NINE_ROUTER_CONTAINER" >/dev/null
  fi

  local size_h
  size_h="$(du -sh "$archive_path" | awk '{print $1}')"
  log_ok "Dong goi thanh cong! File backup duy nhat (${size_h}):"
  echo -e "  ${GREEN}${archive_path}${NC}"
}

restore_9router() {
  local archive_path="${1:-}"
  if [ -z "$archive_path" ]; then
    echo ""
    log_info "Danh sach file backup hien co trong $NINE_ROUTER_BACKUP_DIR:"
    ls -lh "$NINE_ROUTER_BACKUP_DIR"/*.tar.gz 2>/dev/null || echo "  (Chua co file backup nao)"
    echo ""
    read -rp "-> Nhap duong dan day du toi file 9router-backup-*.tar.gz: " archive_path
  fi

  if [ -z "$archive_path" ] || [ ! -f "$archive_path" ]; then
    log_err "Khong tim thay file backup: '$archive_path'"
    return 1
  fi

  local archive_list
  archive_list="$(tar -tzf "$archive_path" 2>/dev/null || true)"
  if ! grep -qE '^(\./)?(\.env|data/)' <<< "$archive_list"; then
    log_err "File '$archive_path' khong phai goi backup hop le cua 9router (thieu data/ hoac .env)."
    return 1
  fi

  mkdir -p "$NINE_ROUTER_DATA_DIR" "$NINE_ROUTER_BACKUP_DIR"
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
  fi

  if [ -f "$NINE_ROUTER_ENV" ] || [ -n "$(ls -A "$NINE_ROUTER_DATA_DIR" 2>/dev/null || true)" ]; then
    local safety_bak="$NINE_ROUTER_BACKUP_DIR/pre-restore-$(date +%Y%m%d-%H%M%S).tar.gz"
    tar -czf "$safety_bak" -C "$NINE_ROUTER_DIR" $([ -d "$NINE_ROUTER_DATA_DIR" ] && echo "data") $([ -f "$NINE_ROUTER_ENV" ] && echo ".env") 2>/dev/null || true
    chmod 600 "$safety_bak" 2>/dev/null || true
    log_warn "Da tu tao ban sao luu an toan du lieu cu: $safety_bak"
  fi

  local tmp_restore
  tmp_restore="$(mktemp -d /tmp/9router-restore-XXXXXX)"
  tar -xzf "$archive_path" -C "$tmp_restore"

  if [ -d "$tmp_restore/data" ]; then
    rm -rf "$NINE_ROUTER_DATA_DIR"
    mkdir -p "$NINE_ROUTER_DATA_DIR"
    cp -a "$tmp_restore/data/." "$NINE_ROUTER_DATA_DIR/"
  fi
  if [ -f "$tmp_restore/.env" ]; then
    cp -a "$tmp_restore/.env" "$NINE_ROUTER_ENV"
    chmod 600 "$NINE_ROUTER_ENV"
  fi
  rm -rf "$tmp_restore"

  log_ok "Da khoi phuc nguyen trang 9router/data & 9router/.env."
  run_9router_container 0
}

manage_9router_menu() {
  local sub="${1:-}"
  local arg="${2:-}"

  if [ -z "$sub" ]; then
    echo ""
    echo "+------------------------------------------------------------------+"
    echo "|             QUAN LY 9ROUTER AI GATEWAY (DOCKER)                  |"
    echo "+------------------------------------------------------------------+"
    echo -e "  Trang thai: $(container_state_label "$NINE_ROUTER_CONTAINER")"
    echo "+------------------------------------------------------------------+"
    echo "|  1) Bat / Cai dat lan dau 9Router     (start)                    |"
    echo "|  2) Tat chu dong 9Router              (stop - giu nguyen data)   |"
    echo "|  3) Khoi dong lai 9Router             (restart - nap lai .env)   |"
    echo "|  4) Cap nhat image 9Router moi nhat   (update - giu nguyen data) |"
    echo "|  5) Xem trang thai, RAM & Log gan day (status)                   |"
    echo "|  6) Xem log truc tiep (Ctrl+C thoat)  (logs)                     |"
    echo "|  7) Sao luu tron bo 1 file .tar.gz    (backup chuyen server)     |"
    echo "|  8) Khoi phuc tu file .tar.gz         (restore tren server moi)  |"
    echo "|  0) Quay lai / Thoat                                             |"
    echo "+------------------------------------------------------------------+"
    read -rp "-> Chon thao tac cho 9Router (1-8 / 0): " sub
  fi

  case "$sub" in
    1|start|up)       start_9router ;;
    2|stop|down)      stop_9router ;;
    3|restart)        restart_9router ;;
    4|update|pull)    update_9router ;;
    5|status|ps)      status_9router ;;
    6|logs|log)       logs_9router ;;
    7|backup|export)  backup_9router ;;
    8|restore|import) restore_9router "$arg" ;;
    0|exit|quit)      log_info "Da thoat menu 9Router." ;;
    *)
      log_err "Lenh 9router khong hop le: '$sub'"
      return 1
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Option 12: Guided Full VPS Migration Setup Wizard (A-Z)
# ------------------------------------------------------------------------------
run_new_vps_wizard() {
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|        WIZARD CAI DAT TOAN BO HE THONG TREN VPS MOI (A -> Z)     |"
  echo "+------------------------------------------------------------------+"
  echo "  Quy trinh 6 buoc:"
  echo "    Buoc 1: Cai dat moi truong (Docker, Nginx, Certbot, Swap, UFW)"
  echo "    Buoc 2: Tuy chon cai MongoDB Docker (mount ra ngoai, tu dat pass)"
  echo "    Buoc 3: Cau hinh DB, Tai khoan Admin & tu dong Seed Master Data"
  echo "    Buoc 4: Build & khoi chay web (file-storage, bio-link, portfolio) + 9Router"
  echo "    Buoc 5: Gan Domain, Nginx & SSL cho tung du an"
  echo "    Buoc 6: Kiem tra suc khoe toan he thong"
  echo "+------------------------------------------------------------------+"

  echo ""
  log_info "[BUOC 1/6] Cai dat moi truong he dieu hanh..."
  run_bootstrap

  echo ""
  log_info "[BUOC 2/6] Cai dat MongoDB Docker tren VPS nay..."
  read -rp "-> Ban co muon cai dat & chay MongoDB Local (Docker) ngay khong? (y/n): " use_local_mongo
  if [[ "$use_local_mongo" =~ ^[Yy]$ ]]; then
    start_mongo
  else
    log_info "Bo qua MongoDB Local (ban co the dung MongoDB Atlas/ngoai o Buoc 3)."
  fi

  echo ""
  log_info "[BUOC 3/6] Cau hinh Database, Tai khoan Admin & Seed Master Data..."
  manage_db_config_menu all

  echo ""
  log_info "[BUOC 4/6] Build & khoi chay cac du an Docker..."
  ensure_infra_and_storage
  deploy_biolink
  deploy_datnguyentien

  read -rp "-> Ban co muon cai dat & bat them 9Router AI Gateway khong? (y/n): " want_9r
  if [[ "$want_9r" =~ ^[Yy]$ ]]; then
    start_9router
  fi

  echo ""
  log_info "[BUOC 5/6] Cau hinh Domain, Nginx & SSL cho tung du an..."
  read -rp "-> Ban co muon gan Domain & cau hinh Nginx/SSL ngay khong? (y/n): " want_nx
  if [[ "$want_nx" =~ ^[Yy]$ ]]; then
    manage_nginx_ssl_menu all
  fi

  echo ""
  echo "=================================================================="
  log_ok "[BUOC 6/6] TONG KET & KIEM TRA SUC KHOE HE THONG"
  echo "=================================================================="
  docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
  echo ""
  free -h
  echo ""
  show_nginx_summary
}

# Ensure global shortcuts (`deploy`, `deploy.sh`, `clean-vps`) are ready
install_global_shortcut

# ------------------------------------------------------------------------------
# Main Menu / Direct CLI Dispatcher
# ------------------------------------------------------------------------------
CHOICE="${1:-}"

if [ -z "$CHOICE" ]; then
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|       TRINH QUAN LY BUILD, DEPLOY & MIGRATION VPS ALL-IN-ONE     |"
  echo "+------------------------------------------------------------------+"
  echo "|  1) Build & chay CA 2 DU AN web (datnguyentien + bio-link)       |"
  echo "|  2) Chi build du an datnguyentien (pofology :3000)               |"
  echo "|  3) Chi build du an bio-link      (na2hand  :3005)               |"
  echo "|  4) Don dep file rac & toi uu dung luong o cung VPS              |"
  echo "|  5) Quan ly 9Router (Start/Stop/Restart/Update/Backup/Restore)   |"
  echo "|  6) Keo code & cap nhat deploy.sh moi nhat tu GitHub (git pull)  |"
  echo "+------------------------------------------------------------------+"
  echo "|  7) Cai dat day du moi truong VPS moi (Docker/Nginx/SSL/Swap/UFW)|"
  echo "|  8) Cai dat & Quan ly MongoDB Docker (mount ra ngoai, tu set MK) |"
  echo "|  9) Chon Database, Tai khoan Admin & tu dong Seed Master Data    |"
  echo "| 10) Cau hinh Domain, Nginx & SSL cho tung du an                  |"
  echo "| 11) Sao luu & Khoi phuc toan he thong (Full Migration Backup)    |"
  echo "| 12) Wizard: Cai dat VPS moi tu A -> Z (huong dan tung buoc)      |"
  echo "|  0) Thoat                                                        |"
  echo "+------------------------------------------------------------------+"
  echo -e "  MongoDB : $(container_state_label "$MONGO_CONTAINER")"
  echo -e "  9Router : $(container_state_label "$NINE_ROUTER_CONTAINER")"
  read -rp "-> Nhap lua chon cua ban (1-12 / 0): " CHOICE
fi

case "$CHOICE" in
  1)
    pull_latest_code
    ensure_infra_and_storage
    deploy_biolink
    deploy_datnguyentien
    ;;
  2)
    pull_latest_code
    ensure_infra_and_storage
    deploy_datnguyentien
    ;;
  3)
    pull_latest_code
    ensure_infra_and_storage
    deploy_biolink
    ;;
  4|clean)
    pull_latest_code
    bash "$REPO_DIR/clean-server.sh"
    exit 0
    ;;
  5|9router)
    manage_9router_menu "${2:-}" "${3:-}"
    exit 0
    ;;
  6|pull)
    pull_latest_code
    exit 0
    ;;
  7|bootstrap|init)
    run_bootstrap
    exit 0
    ;;
  8|mongo|mongodb)
    manage_mongo_menu "${2:-}" "${3:-}"
    exit 0
    ;;
  9|db|seed)
    manage_db_config_menu "${2:-}"
    exit 0
    ;;
  10|nginx|ssl|domain)
    manage_nginx_ssl_menu "${2:-}"
    exit 0
    ;;
  11|backup|migration)
    manage_full_backup_menu "${2:-}" "${3:-}"
    exit 0
    ;;
  12|wizard)
    run_new_vps_wizard
    exit 0
    ;;
  0|exit|quit)
    log_info "Da huy thao tac."
    exit 0
    ;;
  *)
    log_err "Lua chon khong hop le: '$CHOICE'. Vui long chon 1-12, 0 hoac dung lenh nhanh (mongo|db|nginx|9router|backup|wizard)."
    exit 1
    ;;
esac

# Prune dangling images and cap build cache to 512MB after web deploys
docker image prune -f >/dev/null 2>&1 || true
docker builder prune -f --keep-storage=512m >/dev/null 2>&1 || true

echo ""
echo "=================================================================="
log_ok "HOAN TAT TRIEN KHAI! DANH SACH CONTAINER DANG CHAY:"
echo "=================================================================="
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
