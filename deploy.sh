#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# DOCKER DEPLOY MANAGER (VPS UBUNTU) - PURE ASCII OUTPUT (NO FONT/EMOJI GLITCH)
# Supported modes:
#   1) Build & run BOTH web projects (datnguyentien.online + bio-link/na2hand.com)
#   2) Build & run datnguyentien only (pofology - port 3000)
#   3) Build & run bio-link only (na2hand.com - port 3005)
#   4) Clean server junk & optimize VPS disk
#   5) Manage 9Router AI Gateway (Start / Stop / Restart / Update / Backup / Restore)
#   6) Pull latest code & deploy.sh from GitHub (git pull)
#
# Quick CLI usage on VPS:
#   bash deploy.sh                         -> Interactive menu (1-6 / 0)
#   bash deploy.sh 1|2|3|4|5|6             -> Run option directly
#   bash deploy.sh 9router start           -> Init (.env) & start 9router
#   bash deploy.sh 9router stop            -> Stop 9router (keeps data & .env)
#   bash deploy.sh 9router restart         -> Restart 9router (reloads .env)
#   bash deploy.sh 9router update          -> Pull latest 9router image & recreate
#   bash deploy.sh 9router status          -> Show status, RAM/CPU & recent logs
#   bash deploy.sh 9router logs            -> Follow live container logs
#   bash deploy.sh 9router backup          -> Create 1 portable .tar.gz archive
#   bash deploy.sh 9router restore <file>  -> Restore full 9router on any server
# ==============================================================================

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NETWORK_NAME="profile-net"
STORAGE_DIR="$REPO_DIR/storage-data"
STORAGE_API_KEY="${STORAGE_API_KEY:-myprofile_storage_2026_key}"
BACKUP_DIR="/tmp/myprofile_deploy_backup"

# 9Router paths
NINE_ROUTER_CONTAINER="9router"
NINE_ROUTER_DIR="$REPO_DIR/9router"
NINE_ROUTER_DATA_DIR="$NINE_ROUTER_DIR/data"
NINE_ROUTER_BACKUP_DIR="$NINE_ROUTER_DIR/backups"
NINE_ROUTER_ENV="$NINE_ROUTER_DIR/.env"
NINE_ROUTER_ENV_EXAMPLE="$NINE_ROUTER_DIR/.env.example"

GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info()  { echo -e "${CYAN}[INFO]${NC} $1"; }
log_ok()    { echo -e "${GREEN}[OK]${NC}   $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_err()   { echo -e "${RED}[ERR]${NC}  $1"; }

# Auto-register global command `deploy.sh` & `deploy` so typing `deploy.sh` works from anywhere
install_global_shortcut() {
  chmod +x "$REPO_DIR/deploy.sh" 2>/dev/null || true
  if [ -w /usr/local/bin ]; then
    ln -sf "$REPO_DIR/deploy.sh" /usr/local/bin/deploy.sh 2>/dev/null || true
    ln -sf "$REPO_DIR/deploy.sh" /usr/local/bin/deploy 2>/dev/null || true
  fi
}

# ------------------------------------------------------------------------------
# Step 1: Safely pull latest code from GitHub (preserves bio-link runtime data)
# ------------------------------------------------------------------------------
pull_latest_code() {
  log_info "Dang cap nhat ma nguon moi nhat tu GitHub (nhanh main)..."
  cd "$REPO_DIR"
  mkdir -p "$BACKUP_DIR"

  for f in config.json auth.json mongo-settings.json shop-store.json analytics-logs.json; do
    if [ -f "$REPO_DIR/bio-link/data/$f" ]; then
      cp -f "$REPO_DIR/bio-link/data/$f" "$BACKUP_DIR/$f"
    fi
  done

  git checkout -- bio-link/data/config.json 2>/dev/null || true
  git pull origin main

  mkdir -p "$REPO_DIR/bio-link/data" "$REPO_DIR/bio-link/uploads"
  for f in config.json auth.json mongo-settings.json shop-store.json analytics-logs.json; do
    if [ -f "$BACKUP_DIR/$f" ]; then
      cp -f "$BACKUP_DIR/$f" "$REPO_DIR/bio-link/data/$f"
    fi
  done

  install_global_shortcut
  log_ok "Da keo ma nguon moi nhat thanh cong!"
}

# ------------------------------------------------------------------------------
# Step 2: Ensure Docker network `profile-net` & `file-storage` container
# ------------------------------------------------------------------------------
ensure_infra_and_storage() {
  docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  if [ ! -d "$STORAGE_DIR/bio-link" ] || [ ! -d "$STORAGE_DIR/pofology" ]; then
    if [ -f "$REPO_DIR/file-storage/migrate-existing-files.sh" ]; then
      log_info "Khoi tao & dong bo file hien co sang kho luu tru tap trung..."
      bash "$REPO_DIR/file-storage/migrate-existing-files.sh"
    fi
  fi

  if docker ps --format '{{.Names}}' | grep -q '^file-storage$'; then
    docker network connect "$NETWORK_NAME" file-storage >/dev/null 2>&1 || true
    log_ok "Container 'file-storage' dang hoat dong tot (port 3010)."
  elif docker ps -a --format '{{.Names}}' | grep -q '^file-storage$'; then
    log_info "Dang bat lai container 'file-storage'..."
    docker start file-storage >/dev/null
    docker network connect "$NETWORK_NAME" file-storage >/dev/null 2>&1 || true
    log_ok "Da bat lai 'file-storage' (port 3010)."
  else
    log_info "Dang build & khoi chay container 'file-storage' (~15MB RAM)..."
    cd "$REPO_DIR/file-storage"
    docker build -t file-storage:latest .
    docker rm -f file-storage >/dev/null 2>&1 || true
    docker run -d \
      --name file-storage \
      --restart unless-stopped \
      --network "$NETWORK_NAME" \
      --memory 32m \
      -p 127.0.0.1:3010:3010 \
      -v "$STORAGE_DIR:/storage" \
      -e STORAGE_API_KEY="$STORAGE_API_KEY" \
      file-storage:latest >/dev/null
    log_ok "Da khoi chay 'file-storage' tai 127.0.0.1:3010."
  fi
}

# ------------------------------------------------------------------------------
# HTTP readiness check helper
# ------------------------------------------------------------------------------
wait_for_http() {
  local name="$1"
  local url="$2"
  local retries=18
  log_info "Dang kiem tra phan hoi cua $name ($url)..."
  for ((i = 1; i <= retries; i++)); do
    local code
    code=$(curl -s -o /dev/null -w "%{http_code}" "$url" || echo "000")
    if [ "$code" = "200" ] || [ "$code" = "301" ] || [ "$code" = "302" ] || [ "$code" = "307" ]; then
      log_ok "$name da san sang phuc vu! (HTTP $code)"
      return 0
    fi
    sleep 1
  done
  log_warn "$name dang khoi dong, kiem tra log bang: docker logs --tail 30 $name"
}

# ------------------------------------------------------------------------------
# Project: datnguyentien.online (pofology -> container `portfolio`, port 3000)
# ------------------------------------------------------------------------------
deploy_datnguyentien() {
  echo ""
  echo "=================================================================="
  log_info "BAT DAU BUILD DU AN: datnguyentien.online (pofology)"
  echo "=================================================================="
  cd "$REPO_DIR/pofology"

  docker build -t portfolio:latest .

  docker rm -f portfolio >/dev/null 2>&1 || true
  docker run -d \
    --name portfolio \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    -p 127.0.0.1:3000:3000 \
    -e FILE_SERVER_URL="http://file-storage:3010" \
    -e STORAGE_API_KEY="$STORAGE_API_KEY" \
    portfolio:latest >/dev/null

  wait_for_http "datnguyentien (portfolio)" "http://127.0.0.1:3000"
}

# ------------------------------------------------------------------------------
# Project: bio-link / na2hand.com (bio-link -> container `bio-link`, port 3005)
# ------------------------------------------------------------------------------
deploy_biolink() {
  echo ""
  echo "=================================================================="
  log_info "BAT DAU BUILD DU AN: bio-link & Shop (na2hand.com)"
  echo "=================================================================="
  cd "$REPO_DIR/bio-link"

  docker build -t bio-link:latest .

  docker rm -f bio-link >/dev/null 2>&1 || true
  docker run -d \
    --name bio-link \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    -p 127.0.0.1:3005:3005 \
    -v "$REPO_DIR/bio-link/data:/app/data" \
    -v "$REPO_DIR/bio-link/uploads:/app/uploads" \
    -e FILE_SERVER_URL="http://file-storage:3010" \
    -e STORAGE_API_KEY="$STORAGE_API_KEY" \
    bio-link:latest >/dev/null

  wait_for_http "bio-link (na2hand.com)" "http://127.0.0.1:3005"
}

# ------------------------------------------------------------------------------
# 9ROUTER AI GATEWAY MANAGER (START / STOP / RESTART / UPDATE / BACKUP / RESTORE)
# ------------------------------------------------------------------------------
gen_random_hex() {
  local bytes="${1:-32}"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$bytes"
  else
    od -An -N "$bytes" -tx1 /dev/urandom | tr -d ' \n'
  fi
}

read_env_val() {
  local file="$1"
  local key="$2"
  local fallback="$3"
  if [ -f "$file" ]; then
    local val
    val=$(grep -E "^${key}=" "$file" | tail -n 1 | cut -d'=' -f2- | tr -d '"\r' || true)
    if [ -n "$val" ]; then
      echo "$val"
      return 0
    fi
  fi
  echo "$fallback"
}

get_9router_state_label() {
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    echo -e "${GREEN}[RUNNING] Dang hoat dong${NC}"
  elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    echo -e "${YELLOW}[STOPPED] Da tat (con container & data)${NC}"
  else
    echo -e "${RED}[NOT INSTALLED] Chua khoi tao${NC}"
  fi
}

ensure_9router_env() {
  mkdir -p "$NINE_ROUTER_DATA_DIR" "$NINE_ROUTER_BACKUP_DIR"

  if [ ! -f "$NINE_ROUTER_ENV" ]; then
    log_info "Chua co file cau hinh $NINE_ROUTER_ENV -> dang tu tao kem khoa bi mat ngau nhien..."
    local jwt_secret api_key_secret machine_salt init_pass
    jwt_secret="$(gen_random_hex 32)"
    api_key_secret="$(gen_random_hex 32)"
    machine_salt="$(gen_random_hex 16)"
    init_pass="9R_$(gen_random_hex 6)"

    if [ -f "$NINE_ROUTER_ENV_EXAMPLE" ]; then
      cp "$NINE_ROUTER_ENV_EXAMPLE" "$NINE_ROUTER_ENV"
      sed -i "s|^JWT_SECRET=.*|JWT_SECRET=${jwt_secret}|" "$NINE_ROUTER_ENV"
      sed -i "s|^API_KEY_SECRET=.*|API_KEY_SECRET=${api_key_secret}|" "$NINE_ROUTER_ENV"
      sed -i "s|^MACHINE_ID_SALT=.*|MACHINE_ID_SALT=${machine_salt}|" "$NINE_ROUTER_ENV"
      sed -i "s|^INITIAL_PASSWORD=.*|INITIAL_PASSWORD=${init_pass}|" "$NINE_ROUTER_ENV"
    else
      cat > "$NINE_ROUTER_ENV" <<EOF
NINE_ROUTER_IMAGE=decolua/9router:latest
NINE_ROUTER_BIND_HOST=127.0.0.1
NINE_ROUTER_PORT=20128
NINE_ROUTER_MEMORY=512m
NODE_ENV=production
PORT=20128
HOSTNAME=0.0.0.0
DATA_DIR=/app/data
JWT_SECRET=${jwt_secret}
API_KEY_SECRET=${api_key_secret}
MACHINE_ID_SALT=${machine_salt}
INITIAL_PASSWORD=${init_pass}
REQUIRE_API_KEY=true
AUTH_COOKIE_SECURE=false
BASE_URL=http://localhost:20128
NEXT_PUBLIC_BASE_URL=http://localhost:20128
EOF
    fi
    chmod 600 "$NINE_ROUTER_ENV"
    log_ok "Da tao file bi mat $NINE_ROUTER_ENV (chmod 600)."
    log_warn "Mat khau dang nhap lan dau (INITIAL_PASSWORD): ${init_pass}"
    log_warn "Ban co the xem/sua bat ky luc nao trong: $NINE_ROUTER_ENV"
  fi
}

run_9router_container() {
  local force_pull="${1:-0}"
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

  wait_for_http "9router" "http://127.0.0.1:${host_port}"
  log_ok "9Router dang lang nghe tai ${bind_host}:${host_port} (RAM limit: ${mem_limit})."
}

start_9router() {
  echo ""
  echo "=================================================================="
  log_info "KHOI CHAY CONTAINER: 9Router AI Gateway"
  echo "=================================================================="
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
    wait_for_http "9router" "http://127.0.0.1:${host_port}"
  else
    run_9router_container 0
  fi
}

stop_9router() {
  echo ""
  log_info "Dang tat chu dong container '9router' (giu nguyen 100% data & .env)..."
  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
    log_ok "Da tat '9router'. Bat lai bat ky luc nao bang: bash deploy.sh 9router start"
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
  echo -e "TRANG THAI 9ROUTER: $(get_9router_state_label)"
  echo "=================================================================="
  if docker ps -a --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker ps -a --filter "name=^/${NINE_ROUTER_CONTAINER}$" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
  fi
  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    echo ""
    docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}" "$NINE_ROUTER_CONTAINER"
    echo ""
    log_info "20 dong log gan nhat cua 9router:"
    docker logs --tail 20 "$NINE_ROUTER_CONTAINER" 2>&1 || true
  fi
  if [ -d "$NINE_ROUTER_DATA_DIR" ]; then
    echo ""
    log_info "Dung luong du lieu ben vung ($NINE_ROUTER_DATA_DIR): $(du -sh "$NINE_ROUTER_DATA_DIR" 2>/dev/null | awk '{print $1}')"
  fi
}

logs_9router() {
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

  # Pause 1-2s so SQLite flushes WAL cleanly before archiving
  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    was_running=1
    log_info "Tam dung nhe 9router (~2 giay) de dam bao file SQLite toan ven khi nen..."
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
  fi

  mkdir -p "$stage_dir/data"
  if [ -d "$NINE_ROUTER_DATA_DIR" ]; then
    cp -a "$NINE_ROUTER_DATA_DIR/." "$stage_dir/data/"
  fi
  if [ -f "$NINE_ROUTER_ENV" ]; then
    cp -a "$NINE_ROUTER_ENV" "$stage_dir/.env"
  fi
  if [ -f "/etc/nginx/sites-available/9router" ]; then
    cp -a "/etc/nginx/sites-available/9router" "$stage_dir/nginx-9router.conf" 2>/dev/null || true
  fi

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
  echo ""
  log_info "Cach chuyen sang server moi khong can cau hinh lai tu dau:"
  echo "  1. Copy file backup nay ve may hoac sang server moi:"
  echo "     scp root@<IP_SERVER_CU>:${archive_path} ./"
  echo "  2. Tren server moi chay dung 1 lenh:"
  echo "     bash deploy.sh 9router restore /duong/dan/toi/$(basename "$archive_path")"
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

  if ! tar -tzf "$archive_path" | grep -qE '^(\./)?(\.env|data/)'; then
    log_err "File '$archive_path' khong phai goi backup hop le cua 9router (thieu data/ hoac .env)."
    return 1
  fi

  echo ""
  echo "=================================================================="
  log_info "KHOI PHUC TOAN BO 9ROUTER TU: $archive_path"
  echo "=================================================================="

  mkdir -p "$NINE_ROUTER_DATA_DIR" "$NINE_ROUTER_BACKUP_DIR"

  if docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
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

  log_ok "Da khoi phuc nguyen trang 9router/data & 9router/.env (giu nguyen API Key, OAuth Token, Combo & Mat khau)."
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
    echo -e "  Trang thai: $(get_9router_state_label)"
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
      log_err "Lenh 9router khong hop le: '$sub' (ho tro: start|stop|restart|update|status|logs|backup|restore)."
      exit 1
      ;;
  esac
}

# Ensure global shortcut is ready
install_global_shortcut

# ------------------------------------------------------------------------------
# Main Menu (Or pass argument: 1 / 2 / 3 / 4 / 5 / 6 / pull / 9router <cmd>)
# ------------------------------------------------------------------------------
CHOICE="${1:-}"

if [ -z "$CHOICE" ]; then
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|         TRINH QUAN LY BUILD & DEPLOY DOCKER TREN VPS             |"
  echo "+------------------------------------------------------------------+"
  echo "|  1) Build & chay CA 2 DU AN web (datnguyentien + bio-link)       |"
  echo "|  2) Chi build du an datnguyentien (datnguyentien.online :3000)   |"
  echo "|  3) Chi build du an bio-link      (na2hand.com          :3005)   |"
  echo "|  4) Don dep file rac & toi uu dung luong o cung VPS              |"
  echo "|  5) Quan ly 9Router (Start/Stop/Restart/Update/Backup/Restore)   |"
  echo "|  6) Keo code & cap nhat deploy.sh moi nhat tu GitHub (git pull)  |"
  echo "|  0) Thoat                                                        |"
  echo "+------------------------------------------------------------------+"
  echo -e "  Trang thai 9Router: $(get_9router_state_label)"
  read -rp "-> Nhap lua chon cua ban (1 / 2 / 3 / 4 / 5 / 6 / 0): " CHOICE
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
  4)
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
  0)
    log_info "Da huy thao tac."
    exit 0
    ;;
  *)
    log_err "Lua chon khong hop le: '$CHOICE'. Vui long chon 1-6, 0 hoac '9router <lenh>'."
    exit 1
    ;;
esac

# Prune dangling images and cap build cache to 512MB
docker image prune -f >/dev/null 2>&1 || true
docker builder prune -f --keep-storage=512m >/dev/null 2>&1 || true

echo ""
echo "=================================================================="
log_ok "HOAN TAT TRIEN KHAI! DANH SACH CONTAINER DANG CHAY:"
echo "=================================================================="
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
