#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# MODULE 8: QUAN LY MONGODB DOCKER TREN VPS (MOUNT RA NGOAI, AUTH, AVX CHECK)
# Tat ca tai khoan/mat khau do nguoi dung tu quyet dinh & nhap tay (KHONG tu set).
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

mongo_shell_bin() {
  if docker exec "$MONGO_CONTAINER" sh -c 'command -v mongosh >/dev/null 2>&1'; then
    echo "mongosh"
  else
    echo "mongo"
  fi
}

check_cpu_avx() {
  if grep -qwi "avx" /proc/cpuinfo 2>/dev/null; then
    return 0
  fi
  return 1
}

wait_for_mongo() {
  local root_user="$1"
  local root_pass="$2"
  local retries="${3:-35}"
  log_info "Dang cho MongoDB khoi dong & xac thuc root user..."
  for ((i = 1; i <= retries; i++)); do
    if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
      log_err "Container '${MONGO_CONTAINER}' da dung dot ngot! Xem log:"
      docker logs --tail 25 "$MONGO_CONTAINER" 2>&1 || true
      return 1
    fi
    local sh_bin
    sh_bin="$(mongo_shell_bin 2>/dev/null || echo mongosh)"
    if docker exec -e "M_USER=${root_user}" -e "M_PASS=${root_pass}" "$MONGO_CONTAINER" \
      sh -c "${sh_bin} --quiet -u \"\$M_USER\" -p \"\$M_PASS\" --authenticationDatabase admin --eval 'db.adminCommand({ ping: 1 }).ok'" \
      2>/dev/null | grep -q "1"; then
      log_ok "MongoDB Docker da san sang va xac thuc thanh cong!"
      return 0
    fi
    sleep 1
  done
  log_warn "MongoDB chua phan hoi sau ${retries}s. Kiem tra: docker logs --tail 30 ${MONGO_CONTAINER}"
  return 1
}

configure_mongo_env() {
  mkdir -p "$MONGO_DATA_DIR" "$MONGO_CONFIG_DIR" "$MONGO_BACKUP_DIR"

  local cur_img cur_bind cur_port cur_mem cur_cache cur_user cur_pass
  cur_img="$(read_env_val "$MONGO_ENV" "MONGO_IMAGE" "")"
  cur_bind="$(read_env_val "$MONGO_ENV" "MONGO_BIND_HOST" "")"
  cur_port="$(read_env_val "$MONGO_ENV" "MONGO_PORT" "")"
  cur_mem="$(read_env_val "$MONGO_ENV" "MONGO_MEMORY" "")"
  cur_cache="$(read_env_val "$MONGO_ENV" "MONGO_WT_CACHE_GB" "")"
  cur_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
  cur_pass="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"

  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|         CAU HINH MONGODB DOCKER (NGUOI DUNG TU DAT MAT KHAU)     |"
  echo "+------------------------------------------------------------------+"

  # 1. CPU AVX check & image selection
  local rec_img="mongo:7"
  if check_cpu_avx; then
    log_ok "Kiem tra CPU: CO ho tro tap lenh AVX -> chay muot mongo:7."
  else
    rec_img="mongo:4.4"
    log_warn "Kiem tra CPU: KHONG ho tro AVX! Ban mongo:5+ se bi crash 'Illegal instruction'."
    log_warn "Khuyen nghi CHON mongo:4.4 cho VPS nay."
  fi

  local chosen_img="$cur_img"
  if [ -n "$cur_img" ]; then
    echo "  Image MongoDB hien tai: $cur_img"
    read -rp "  -> Giu nguyen image nay? (y/n): " keep_img
    if ! [[ "$keep_img" =~ ^[Yy]$ ]]; then
      chosen_img=""
    fi
  fi
  if [ -z "$chosen_img" ]; then
    echo "  Chon phien ban Docker MongoDB:"
    echo "    1) mongo:7   (moi, can CPU AVX)"
    echo "    2) mongo:6   (on dinh, can CPU AVX)"
    echo "    3) mongo:4.4 (tuong thich VPS KHONG co AVX)"
    echo "    4) Tu nhap tag khac"
    read -rp "  -> Lua chon (de xuat ${rec_img} - nhap 1/2/3/4): " img_opt
    case "$img_opt" in
      1) chosen_img="mongo:7" ;;
      2) chosen_img="mongo:6" ;;
      3) chosen_img="mongo:4.4" ;;
      4) prompt_nonempty chosen_img "Docker image MongoDB (VD: mongo:7.0)" "" ;;
      *) chosen_img="$rec_img" ;;
    esac
  fi

  # 2. Root credentials (STRICT: user decides and enters manually!)
  echo ""
  log_info "Thiet lap tai khoan quan tri cao nhat (Root) cua MongoDB:"
  if [ -n "$(ls -A "$MONGO_DATA_DIR" 2>/dev/null || true)" ] && [ -z "$cur_user" ]; then
    log_warn "Thu muc $MONGO_DATA_DIR da co du lieu! Hay nhap DUNG tai khoan root da tao truoc do."
  fi
  local root_user root_pass
  prompt_nonempty root_user "MongoDB Root Username (VD: rootadmin)" "$cur_user"
  prompt_secret_confirm root_pass "MongoDB Root Password" "$cur_pass"

  # 3. Port & Bind host
  local bind_host="${cur_bind:-}"
  local host_port="${cur_port:-27017}"
  if [ -z "$bind_host" ]; then
    echo ""
    echo "  Chon pham vi mo cong MongoDB:"
    echo "    1) Chi mo noi bo 127.0.0.1 (AN TOAN NHAT - dung Navicat qua SSH Tunnel)"
    echo "    2) Mo ra internet 0.0.0.0  (KHONG khuyen nghi neu khong chan IP bang UFW)"
    read -rp "  -> Chon (1 / 2): " bind_opt
    if [ "$bind_opt" = "2" ]; then
      log_warn "Canh bao: Cong MongoDB se mo tren 0.0.0.0 - hay dam bao mat khau rat manh!"
      bind_host="0.0.0.0"
    else
      bind_host="127.0.0.1"
    fi
  else
    echo "  Bind host hien tai: ${bind_host}:${host_port}"
    read -rp "  -> Doi dia chi bind/cong? (y/n): " chg_bind
    if [[ "$chg_bind" =~ ^[Yy]$ ]]; then
      echo "    1) 127.0.0.1 (noi bo + Navicat SSH Tunnel)"
      echo "    2) 0.0.0.0   (cong khai)"
      read -rp "  -> Chon (1 / 2): " bind_opt
      [ "$bind_opt" = "2" ] && bind_host="0.0.0.0" || bind_host="127.0.0.1"
      read -rp "  -> Nhap cong host (Enter giu ${host_port}): " new_port
      [ -n "$new_port" ] && host_port="$new_port"
    fi
  fi

  # 4. RAM & WiredTiger cache cap (auto-tuned for VPS RAM)
  local ram_mb mem_limit wt_cache
  ram_mb="$(get_total_ram_mb)"
  if [ -n "$cur_mem" ]; then
    mem_limit="$cur_mem"
  elif [ "$ram_mb" -le 1500 ]; then
    mem_limit="384m"
  else
    mem_limit="512m"
  fi
  wt_cache="${cur_cache:-0.25}"

  upsert_env_file "$MONGO_ENV" "MONGO_IMAGE" "$chosen_img"
  upsert_env_file "$MONGO_ENV" "MONGO_BIND_HOST" "$bind_host"
  upsert_env_file "$MONGO_ENV" "MONGO_PORT" "$host_port"
  upsert_env_file "$MONGO_ENV" "MONGO_MEMORY" "$mem_limit"
  upsert_env_file "$MONGO_ENV" "MONGO_WT_CACHE_GB" "$wt_cache"
  upsert_env_file "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "$root_user"
  upsert_env_file "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "$root_pass"
  chmod 600 "$MONGO_ENV"
  log_ok "Da luu cau hinh MongoDB vao $MONGO_ENV (chmod 600)."
}

run_mongo_container() {
  ensure_docker_available
  if [ ! -f "$MONGO_ENV" ] || [ -z "$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")" ]; then
    configure_mongo_env
  fi

  mkdir -p "$MONGO_DATA_DIR" "$MONGO_CONFIG_DIR" "$MONGO_BACKUP_DIR"
  docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  local img bind_host host_port mem_limit wt_cache root_user root_pass
  img="$(read_env_val "$MONGO_ENV" "MONGO_IMAGE" "mongo:7")"
  bind_host="$(read_env_val "$MONGO_ENV" "MONGO_BIND_HOST" "127.0.0.1")"
  host_port="$(read_env_val "$MONGO_ENV" "MONGO_PORT" "27017")"
  mem_limit="$(read_env_val "$MONGO_ENV" "MONGO_MEMORY" "384m")"
  wt_cache="$(read_env_val "$MONGO_ENV" "MONGO_WT_CACHE_GB" "0.25")"
  root_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
  root_pass="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"

  if [ -z "$root_user" ] || [ -z "$root_pass" ]; then
    log_err "Thieu tai khoan/mat khau root trong $MONGO_ENV."
    return 1
  fi

  if ! docker image inspect "$img" >/dev/null 2>&1; then
    log_info "Dang keo Docker image '$img'..."
    docker pull "$img"
  fi

  docker rm -f "$MONGO_CONTAINER" >/dev/null 2>&1 || true
  docker run -d \
    --name "$MONGO_CONTAINER" \
    --restart unless-stopped \
    --network "$NETWORK_NAME" \
    --memory "$mem_limit" \
    --label keep=true \
    --label managed-by=myprofile-deploy \
    -p "${bind_host}:${host_port}:27017" \
    -v "$MONGO_DATA_DIR:/data/db" \
    -v "$MONGO_CONFIG_DIR:/data/configdb" \
    -e "MONGO_INITDB_ROOT_USERNAME=${root_user}" \
    -e "MONGO_INITDB_ROOT_PASSWORD=${root_pass}" \
    "$img" \
    mongod --auth --wiredTigerCacheSizeGB "$wt_cache" >/dev/null

  wait_for_mongo "$root_user" "$root_pass" 40
  echo ""
  log_ok "MongoDB Docker dang hoat dong:"
  echo "  - Container   : $MONGO_CONTAINER ($img, RAM limit: $mem_limit, cache: ${wt_cache}GB)"
  echo "  - Host bind   : ${bind_host}:${host_port}"
  echo "  - Docker DNS  : mongodb:27017 (trong mang $NETWORK_NAME)"
  echo "  - Data mount  : $MONGO_DATA_DIR -> /data/db"
  echo "  - Config mount: $MONGO_CONFIG_DIR -> /data/configdb"
}

start_mongo() {
  ensure_docker_available
  if docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_ok "Container '$MONGO_CONTAINER' dang chay san roi!"
    status_mongo
    return 0
  elif docker ps -a --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$" && [ -f "$MONGO_ENV" ]; then
    log_info "Dang bat lai container '$MONGO_CONTAINER' dang tam dung..."
    docker start "$MONGO_CONTAINER" >/dev/null
    docker network connect "$NETWORK_NAME" "$MONGO_CONTAINER" >/dev/null 2>&1 || true
    local ru rp
    ru="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
    rp="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"
    wait_for_mongo "$ru" "$rp" 30
  else
    configure_mongo_env
    run_mongo_container
  fi
}

stop_mongo() {
  ensure_docker_available
  log_info "Dang tat chu dong container '$MONGO_CONTAINER' (giu nguyen 100% $MONGO_DATA_DIR)..."
  if docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    docker stop -t 15 "$MONGO_CONTAINER" >/dev/null
    log_ok "Da tat '$MONGO_CONTAINER'. Du lieu van duoc giu an toan tai $MONGO_DATA_DIR."
  else
    log_warn "Container '$MONGO_CONTAINER' hien khong chay."
  fi
}

restart_mongo() {
  ensure_docker_available
  log_info "Dang khoi dong lai container '$MONGO_CONTAINER' (nap lai $MONGO_ENV)..."
  run_mongo_container
}

status_mongo() {
  echo ""
  echo "=================================================================="
  echo -e "TRANG THAI MONGODB DOCKER: $(container_state_label "$MONGO_CONTAINER")"
  echo "=================================================================="
  if command -v docker >/dev/null 2>&1 && docker ps -a --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    docker ps -a --filter "name=^/${MONGO_CONTAINER}$" --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"
  fi
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    echo ""
    docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}" "$MONGO_CONTAINER"
    echo ""
    log_info "15 dong log gan nhat cua $MONGO_CONTAINER:"
    docker logs --tail 15 "$MONGO_CONTAINER" 2>&1 || true
  fi
  if [ -d "$MONGO_DATA_DIR" ]; then
    echo ""
    log_info "Dung luong du lieu ($MONGO_DATA_DIR): $(du -sh "$MONGO_DATA_DIR" 2>/dev/null | awk '{print $1}')"
  fi
}

logs_mongo() {
  ensure_docker_available
  log_info "Dang mo log truc tiep cua $MONGO_CONTAINER (Ctrl+C de thoat)..."
  docker logs -f --tail 80 "$MONGO_CONTAINER"
}

# Programmatic helper used by both menu and db-config.sh
# Usage: create_mongo_db_user <db_name> <username> <password> [grant_cluster_monitor=0|1]
create_mongo_db_user() {
  local target_db="$1"
  local app_user="$2"
  local app_pass="$3"
  local grant_monitor="${4:-0}"

  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_err "Container '$MONGO_CONTAINER' chua chay!"
    return 1
  fi

  local root_user root_pass sh_bin
  root_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
  root_pass="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"
  if [ -z "$root_user" ] || [ -z "$root_pass" ]; then
    log_err "Khong tim thay thong tin root trong $MONGO_ENV."
    return 1
  fi

  sh_bin="$(mongo_shell_bin)"
  log_info "Dang tao/cap nhat user '${app_user}' cho database '${target_db}'..."

  if [ "$sh_bin" = "mongosh" ]; then
    docker exec -i \
      -e "ROOT_USER=${root_user}" \
      -e "ROOT_PASS=${root_pass}" \
      -e "TARGET_DB=${target_db}" \
      -e "APP_USER=${app_user}" \
      -e "APP_PASS=${app_pass}" \
      -e "GRANT_MONITOR=${grant_monitor}" \
      "$MONGO_CONTAINER" sh -c 'cat > /tmp/.myprofile_user.js && mongosh --quiet --norc -u "$ROOT_USER" -p "$ROOT_PASS" --authenticationDatabase admin --file /tmp/.myprofile_user.js; rc=$?; rm -f /tmp/.myprofile_user.js; exit $rc' <<'EOF'
const targetDbName = process.env.TARGET_DB;
const appUser = process.env.APP_USER;
const appPass = process.env.APP_PASS;
const grantMonitor = process.env.GRANT_MONITOR === "1";

const tdb = db.getSiblingDB(targetDbName);
const roles = [{ role: "readWrite", db: targetDbName }];
if (grantMonitor) {
  roles.push({ role: "clusterMonitor", db: "admin" });
  roles.push({ role: "readAnyDatabase", db: "admin" });
}

const existing = tdb.getUser(appUser);
if (existing) {
  tdb.updateUser(appUser, { pwd: appPass, roles: roles });
  print("[OK] Updated existing user '" + appUser + "' on db '" + targetDbName + "'");
} else {
  tdb.createUser({ user: appUser, pwd: appPass, roles: roles });
  print("[OK] Created user '" + appUser + "' on db '" + targetDbName + "'");
}
EOF
  else
    # Legacy mongo 4.4 shell (passes credentials via stdin JSON, never in argv/ps)
    local payload_json
    payload_json="$(jq -nc --arg db "$target_db" --arg u "$app_user" --arg p "$app_pass" --arg m "$grant_monitor" \
      '{db:$db, user:$u, pass:$p, monitor:($m=="1")}')"
    {
      printf 'var __cfg = %s;\n' "$payload_json"
      cat <<'EOF'
var tdb = db.getSiblingDB(__cfg.db);
var roles = [{ role: "readWrite", db: __cfg.db }];
if (__cfg.monitor) {
  roles.push({ role: "clusterMonitor", db: "admin" });
  roles.push({ role: "readAnyDatabase", db: "admin" });
}
var existing = tdb.getUser(__cfg.user);
if (existing) {
  tdb.updateUser(__cfg.user, { pwd: __cfg.pass, roles: roles });
  print("[OK] Updated existing user '" + __cfg.user + "' on db '" + __cfg.db + "'");
} else {
  tdb.createUser({ user: __cfg.user, pwd: __cfg.pass, roles: roles });
  print("[OK] Created user '" + __cfg.user + "' on db '" + __cfg.db + "'");
}
EOF
    } | docker exec -i -e "ROOT_USER=${root_user}" -e "ROOT_PASS=${root_pass}" \
      "$MONGO_CONTAINER" sh -c 'mongo --quiet -u "$ROOT_USER" -p "$ROOT_PASS" --authenticationDatabase admin'
  fi
  log_ok "Da cap quyen user '${app_user}' tren database '${target_db}' thanh cong!"
}

create_mongo_db_user_interactive() {
  ensure_docker_available
  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_err "Hay bat MongoDB Docker truoc khi tao user!"
    return 1
  fi
  local db_name u_name u_pass mon="0"
  prompt_nonempty db_name "ten Database can tao/cap quyen (VD: na2hand_shop)" ""
  prompt_nonempty u_name "ten User cho Database '${db_name}'" ""
  prompt_secret_confirm u_pass "Mat khau cho User '${u_name}'" ""
  read -rp "  -> Cap them quyen doc thong ke cum (cho pofology Mongo Monitor)? (y/n): " m_ans
  [[ "$m_ans" =~ ^[Yy]$ ]] && mon="1"
  create_mongo_db_user "$db_name" "$u_name" "$u_pass" "$mon"
}

backup_mongo() {
  ensure_docker_available
  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_err "Container '$MONGO_CONTAINER' phai dang chay de dump nhat quan bang mongodump!"
    return 1
  fi
  mkdir -p "$MONGO_BACKUP_DIR"
  local root_user root_pass ts out_file
  root_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
  root_pass="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"
  ts="$(date +%Y%m%d-%H%M%S)"
  out_file="${1:-$MONGO_BACKUP_DIR/mongo-backup-${ts}.archive.gz}"

  log_info "Dang dump toan bo MongoDB bang mongodump --archive --gzip..."
  docker exec -e "M_USER=${root_user}" -e "M_PASS=${root_pass}" "$MONGO_CONTAINER" \
    sh -c 'mongodump --username="$M_USER" --password="$M_PASS" --authenticationDatabase=admin --archive --gzip' \
    > "$out_file"
  chmod 600 "$out_file"
  local sz
  sz="$(du -sh "$out_file" | awk '{print $1}')"
  log_ok "Da sao luu MongoDB thanh cong (${sz}): $out_file"
}

restore_mongo() {
  ensure_docker_available
  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_err "Container '$MONGO_CONTAINER' phai dang chay de khoi phuc bang mongorestore!"
    return 1
  fi
  local archive_path="${1:-}"
  if [ -z "$archive_path" ]; then
    log_info "Danh sach file backup MongoDB trong $MONGO_BACKUP_DIR:"
    ls -lh "$MONGO_BACKUP_DIR"/*.archive.gz 2>/dev/null || echo "  (Chua co file backup nao)"
    read -rp "-> Nhap duong dan file .archive.gz can khoi phuc: " archive_path
  fi
  if [ -z "$archive_path" ] || [ ! -f "$archive_path" ]; then
    log_err "Khong tim thay file: '$archive_path'"
    return 1
  fi

  local root_user root_pass
  root_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
  root_pass="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"

  log_info "Dang khoi phuc MongoDB tu $archive_path..."
  docker exec -i -e "M_USER=${root_user}" -e "M_PASS=${root_pass}" "$MONGO_CONTAINER" \
    sh -c 'mongorestore --username="$M_USER" --password="$M_PASS" --authenticationDatabase=admin --archive --gzip --drop' \
    < "$archive_path"
  log_ok "Da khoi phuc toan bo du lieu MongoDB thanh cong!"
}

show_navicat_guide() {
  local vps_ip host_port root_user
  vps_ip="$(get_public_ip)"
  host_port="$(read_env_val "$MONGO_ENV" "MONGO_PORT" "27017")"
  root_user="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "<root_user>")"
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|         HUONG DAN KET NOI NAVICAT DEN MONGODB LOCAL (AN TOAN)    |"
  echo "+------------------------------------------------------------------+"
  echo "  1. Tab [General]:"
  echo "     - Connection Type       : Standalone"
  echo "     - Host                  : 127.0.0.1"
  echo "     - Port                  : ${host_port}"
  echo "     - Authentication        : Password"
  echo "     - Authentication DB     : admin"
  echo "     - User Name             : ${root_user}"
  echo "     - Password              : <mat khau ban da dat>"
  echo ""
  echo "  2. Tab [SSH] (bat 'Use SSH tunnel'):"
  echo "     - Host                  : ${vps_ip:-<IP_VPS>}"
  echo "     - Port                  : 22"
  echo "     - User Name             : root"
  echo "     - Authentication Method : Password (hoac Public Key)"
  echo "+------------------------------------------------------------------+"
}

manage_mongo_menu() {
  local sub="${1:-}"
  local arg="${2:-}"

  if [ -z "$sub" ]; then
    echo ""
    echo "+------------------------------------------------------------------+"
    echo "|              QUAN LY MONGODB DOCKER TREN VPS                     |"
    echo "+------------------------------------------------------------------+"
    echo -e "  Trang thai: $(container_state_label "$MONGO_CONTAINER")"
    echo "+------------------------------------------------------------------+"
    echo "|  1) Cai dat / Khoi chay MongoDB Docker      (start)              |"
    echo "|  2) Tat chu dong MongoDB                    (stop - giu data)    |"
    echo "|  3) Khoi dong lai MongoDB                   (restart)            |"
    echo "|  4) Cau hinh lai MongoDB (.env) & chay lai  (reconfigure)        |"
    echo "|  5) Xem trang thai, RAM & Log gan day       (status)             |"
    echo "|  6) Xem log truc tiep (Ctrl+C thoat)        (logs)               |"
    echo "|  7) Tao Database & User rieng cho du an     (create-user)        |"
    echo "|  8) Sao luu MongoDB (.archive.gz)           (backup)             |"
    echo "|  9) Khoi phuc MongoDB tu .archive.gz        (restore)            |"
    echo "| 10) Huong dan ket noi Navicat (SSH Tunnel)  (navicat)            |"
    echo "|  0) Quay lai / Thoat                                             |"
    echo "+------------------------------------------------------------------+"
    read -rp "-> Chon thao tac cho MongoDB (1-10 / 0): " sub
  fi

  case "$sub" in
    1|start|up)       start_mongo ;;
    2|stop|down)      stop_mongo ;;
    3|restart)        restart_mongo ;;
    4|reconfigure)    configure_mongo_env && run_mongo_container ;;
    5|status|ps)      status_mongo ;;
    6|logs|log)       logs_mongo ;;
    7|create-user)    create_mongo_db_user_interactive ;;
    8|backup)         backup_mongo "$arg" ;;
    9|restore)        restore_mongo "$arg" ;;
    10|navicat)       show_navicat_guide ;;
    0|exit|quit)      log_info "Da thoat menu MongoDB." ;;
    *)
      log_err "Lenh mongodb khong hop le: '$sub'"
      return 1
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  manage_mongo_menu "$@"
fi
