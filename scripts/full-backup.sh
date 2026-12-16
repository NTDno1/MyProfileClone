#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# MODULE 11: SAO LUU & KHOI PHUC TOAN BO HE THONG DE CHUYEN SERVER (ALL-IN-ONE)
# Dong goi 1 file .tar.gz duy nhat gom:
#   - storage-data/, bio-link/data/, bio-link/uploads/, pofology/data/, 9router/data/
#   - MongoDB Local dump (mongodump --archive --gzip) neu dang chay
#   - Toan bo file .env (.deploy.env, mongodb.env, pofology/.env, bio-link/.env, 9router/.env)
#   - Cau hinh Nginx (/etc/nginx/sites-available/{portfolio,na2hand,9router})
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=mongo-manager.sh
source "$SCRIPT_DIR/mongo-manager.sh"

run_full_backup() {
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|        SAO LUU TOAN BO HE THONG DE CHUYEN SERVER (FULL BACKUP)   |"
  echo "+------------------------------------------------------------------+"

  mkdir -p "$FULL_BACKUP_DIR"
  local ts archive_path stage_dir r9_was_running=0
  ts="$(date +%Y%m%d-%H%M%S)"
  archive_path="$FULL_BACKUP_DIR/full-migration-${ts}.tar.gz"
  stage_dir="$(mktemp -d /tmp/myprofile-full-backup-XXXXXX)"

  # 1. Pause 9router briefly (~2s) so SQLite WAL flushes cleanly
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    r9_was_running=1
    log_info "Tam dung nhe 9router (~2 giay) de dam bao SQLite toan ven..."
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
  fi

  # 2. Copy persistent data folders
  log_info "1/5. Dang gom du lieu storage-data, bio-link, pofology & 9router..."
  mkdir -p "$stage_dir/data" "$stage_dir/envs" "$stage_dir/nginx"
  [ -d "$STORAGE_DIR" ]         && cp -a "$STORAGE_DIR" "$stage_dir/data/storage-data"
  [ -d "$BIOLINK_DATA_DIR" ]    && cp -a "$BIOLINK_DATA_DIR" "$stage_dir/data/bio-link-data"
  [ -d "$BIOLINK_UPLOADS_DIR" ] && cp -a "$BIOLINK_UPLOADS_DIR" "$stage_dir/data/bio-link-uploads"
  [ -d "$POFOLOGY_DATA_DIR" ]   && cp -a "$POFOLOGY_DATA_DIR" "$stage_dir/data/pofology-data"
  [ -d "$NINE_ROUTER_DATA_DIR" ] && cp -a "$NINE_ROUTER_DATA_DIR" "$stage_dir/data/9router-data"

  # Resume 9router immediately after copying its SQLite data
  if [ "$r9_was_running" = "1" ]; then
    docker start "$NINE_ROUTER_CONTAINER" >/dev/null
    log_ok "Da bat lai 9router ngay lap tuc."
  fi

  # 3. Consistent hot mongodump if local MongoDB Docker is running
  local has_mongo_dump="no"
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    log_info "2/5. Dang dump nhat quan MongoDB Local bang mongodump --archive --gzip..."
    if backup_mongo "$stage_dir/mongo-dump.archive.gz"; then
      has_mongo_dump="yes"
    fi
  else
    log_warn "2/5. Khong thay MongoDB Local dang chay -> bo qua mongodump."
  fi

  # 4. Copy all .env secret configs
  log_info "3/5. Dang sao luu cac file cau hinh .env..."
  [ -f "$DEPLOY_ENV_FILE" ] && cp -a "$DEPLOY_ENV_FILE" "$stage_dir/envs/.deploy.env"
  [ -f "$MONGO_ENV" ]       && cp -a "$MONGO_ENV" "$stage_dir/envs/mongodb.env"
  [ -f "$POFOLOGY_ENV" ]    && cp -a "$POFOLOGY_ENV" "$stage_dir/envs/pofology.env"
  [ -f "$BIOLINK_ENV" ]     && cp -a "$BIOLINK_ENV" "$stage_dir/envs/bio-link.env"
  [ -f "$NINE_ROUTER_ENV" ] && cp -a "$NINE_ROUTER_ENV" "$stage_dir/envs/9router.env"

  # 5. Copy managed Nginx vhosts
  log_info "4/5. Dang sao luu cau hinh Nginx..."
  for site in portfolio na2hand 9router; do
    if [ -f "/etc/nginx/sites-available/${site}" ]; then
      cp -a "/etc/nginx/sites-available/${site}" "$stage_dir/nginx/${site}.conf" 2>/dev/null || true
    fi
  done

  # Write manifest
  cat > "$stage_dir/manifest.txt" <<EOF
format=myprofile-full-migration-v2
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
hostname=$(hostname 2>/dev/null || echo unknown)
git_branch=$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
git_commit=$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)
mongo_dump=${has_mongo_dump}
EOF

  log_info "5/5. Dang nen thanh 1 file .tar.gz duy nhat..."
  tar -czf "$archive_path" -C "$stage_dir" .
  chmod 600 "$archive_path"
  rm -rf "$stage_dir"

  local sz
  sz="$(du -sh "$archive_path" | awk '{print $1}')"
  echo ""
  log_ok "SAO LUU TOAN HE THONG THANH CONG (${sz}):"
  echo -e "  ${GREEN}${archive_path}${NC}"
  echo ""
  log_info "Cach chuyen sang VPS moi:"
  echo "  1. Copy file sang VPS moi:"
  echo "     scp root@<IP_SERVER_CU>:${archive_path} ./"
  echo "  2. Tren VPS moi chay: deploy backup restore /duong/dan/toi/$(basename "$archive_path")"
}

run_full_restore() {
  local archive_path="${1:-}"
  if [ -z "$archive_path" ]; then
    echo ""
    log_info "Danh sach file Full Backup hien co trong $FULL_BACKUP_DIR:"
    ls -lh "$FULL_BACKUP_DIR"/full-migration-*.tar.gz 2>/dev/null || echo "  (Chua co file backup nao)"
    echo ""
    read -rp "-> Nhap duong dan day du toi file full-migration-*.tar.gz: " archive_path
  fi

  if [ -z "$archive_path" ] || [ ! -f "$archive_path" ]; then
    log_err "Khong tim thay file backup: '$archive_path'"
    return 1
  fi

  local archive_list
  archive_list="$(tar -tzf "$archive_path" 2>/dev/null || true)"
  if ! grep -qE '^(\./)?manifest\.txt$' <<< "$archive_list"; then
    log_err "File '$archive_path' khong phai goi Full Migration Backup hop le (thieu manifest.txt)."
    return 1
  fi

  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|          KHOI PHUC TOAN BO HE THONG TU BAN SAO LUU               |"
  echo "+------------------------------------------------------------------+"

  # Safety backup of existing envs first
  mkdir -p "$FULL_BACKUP_DIR"
  local safety_env_bak="$FULL_BACKUP_DIR/pre-restore-envs-$(date +%Y%m%d-%H%M%S).tar.gz"
  local existing_envs=()
  for ef in "$DEPLOY_ENV_FILE" "$MONGO_ENV" "$POFOLOGY_ENV" "$BIOLINK_ENV" "$NINE_ROUTER_ENV"; do
    [ -f "$ef" ] && existing_envs+=("$ef")
  done
  if [ "${#existing_envs[@]}" -gt 0 ]; then
    tar -czf "$safety_env_bak" "${existing_envs[@]}" 2>/dev/null || true
    chmod 600 "$safety_env_bak" 2>/dev/null || true
    log_warn "Da tao ban sao luu an toan cac file .env cu tai: $safety_env_bak"
  fi

  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/myprofile-full-restore-XXXXXX)"
  tar -xzf "$archive_path" -C "$tmp_dir"

  log_info "Thong tin goi backup:"
  cat "$tmp_dir/manifest.txt"
  echo ""

  # Stop 9router while restoring its data
  local r9_stopped=0
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q "^${NINE_ROUTER_CONTAINER}$"; then
    docker stop -t 10 "$NINE_ROUTER_CONTAINER" >/dev/null
    r9_stopped=1
  fi

  # 1. Restore .env files
  log_info "1/4. Dang khoi phuc cac file cau hinh .env (chmod 600)..."
  [ -f "$tmp_dir/envs/.deploy.env" ]  && { cp -a "$tmp_dir/envs/.deploy.env" "$DEPLOY_ENV_FILE"; chmod 600 "$DEPLOY_ENV_FILE"; }
  [ -f "$tmp_dir/envs/mongodb.env" ]  && { cp -a "$tmp_dir/envs/mongodb.env" "$MONGO_ENV"; chmod 600 "$MONGO_ENV"; }
  [ -f "$tmp_dir/envs/pofology.env" ] && { mkdir -p "$(dirname "$POFOLOGY_ENV")"; cp -a "$tmp_dir/envs/pofology.env" "$POFOLOGY_ENV"; chmod 600 "$POFOLOGY_ENV"; }
  [ -f "$tmp_dir/envs/bio-link.env" ] && { mkdir -p "$(dirname "$BIOLINK_ENV")"; cp -a "$tmp_dir/envs/bio-link.env" "$BIOLINK_ENV"; chmod 600 "$BIOLINK_ENV"; }
  [ -f "$tmp_dir/envs/9router.env" ]  && { mkdir -p "$(dirname "$NINE_ROUTER_ENV")"; cp -a "$tmp_dir/envs/9router.env" "$NINE_ROUTER_ENV"; chmod 600 "$NINE_ROUTER_ENV"; }

  # 2. Restore data folders
  log_info "2/4. Dang khoi phuc storage-data, bio-link, pofology & 9router/data..."
  if [ -d "$tmp_dir/data/storage-data" ]; then
    mkdir -p "$STORAGE_DIR"
    cp -a "$tmp_dir/data/storage-data/." "$STORAGE_DIR/"
  fi
  if [ -d "$tmp_dir/data/bio-link-data" ]; then
    mkdir -p "$BIOLINK_DATA_DIR"
    cp -a "$tmp_dir/data/bio-link-data/." "$BIOLINK_DATA_DIR/"
  fi
  if [ -d "$tmp_dir/data/bio-link-uploads" ]; then
    mkdir -p "$BIOLINK_UPLOADS_DIR"
    cp -a "$tmp_dir/data/bio-link-uploads/." "$BIOLINK_UPLOADS_DIR/"
  fi
  if [ -d "$tmp_dir/data/pofology-data" ]; then
    mkdir -p "$POFOLOGY_DATA_DIR"
    cp -a "$tmp_dir/data/pofology-data/." "$POFOLOGY_DATA_DIR/"
    run_root chown -R 1000:1000 "$POFOLOGY_DATA_DIR" 2>/dev/null || true
  fi
  if [ -d "$tmp_dir/data/9router-data" ]; then
    mkdir -p "$NINE_ROUTER_DATA_DIR"
    cp -a "$tmp_dir/data/9router-data/." "$NINE_ROUTER_DATA_DIR/"
  fi

  # 3. Restore MongoDB dump if included
  if [ -f "$tmp_dir/mongo-dump.archive.gz" ]; then
    log_info "3/4. Phat hien ban dump MongoDB Local trong goi backup..."
    if command -v docker >/dev/null 2>&1; then
      if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
        if [ -f "$MONGO_ENV" ]; then
          log_info "Dang tu khoi chay MongoDB Docker tu mongodb.env vua khoi phuc..."
          run_mongo_container
        fi
      fi
      if docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
        restore_mongo "$tmp_dir/mongo-dump.archive.gz"
      else
        log_warn "Container MongoDB chua chay -> da luu tam file dump tai $MONGO_BACKUP_DIR/restored-mongo.archive.gz"
        mkdir -p "$MONGO_BACKUP_DIR"
        cp -a "$tmp_dir/mongo-dump.archive.gz" "$MONGO_BACKUP_DIR/restored-mongo.archive.gz"
      fi
    fi
  else
    log_info "3/4. Goi backup khong chua dump MongoDB Local (bo qua)."
  fi

  # 4. Optionally restore Nginx HTTP vhosts (only if nginx is installed and user confirms)
  if [ -d "$tmp_dir/nginx" ] && [ -n "$(ls -A "$tmp_dir/nginx" 2>/dev/null || true)" ] && command -v nginx >/dev/null 2>&1; then
    log_info "4/4. Phat hien cau hinh Nginx trong goi backup:"
    ls -1 "$tmp_dir/nginx"
    read -rp "  -> Ban co muon khoi phuc cau hinh Nginx (luu y: SSL Certbot tren VPS moi can xin lai qua muc 10)? (y/n): " rs_nx
    if [[ "$rs_nx" =~ ^[Yy]$ ]]; then
      for cf in "$tmp_dir/nginx"/*.conf; do
        [ -f "$cf" ] || continue
        local sname
        sname="$(basename "$cf" .conf)"
        # Only copy if SSL cert paths exist or it's HTTP-only
        if grep -q 'ssl_certificate ' "$cf" && ! [ -f "$(awk '/ssl_certificate /{print $2; exit}' "$cf" | tr -d ';')" ]; then
          log_warn "Bo qua '${sname}' vi chung chi SSL cu chua ton tai tren VPS moi -> hay dung muc 10 de tao lai!"
        else
          run_root cp -a "$cf" "/etc/nginx/sites-available/${sname}"
          run_root ln -sf "/etc/nginx/sites-available/${sname}" "/etc/nginx/sites-enabled/${sname}"
        fi
      done
      run_root nginx -t && run_root systemctl reload nginx || log_warn "Kiem tra lai Nginx bang muc 10."
    fi
  else
    log_info "4/4. Khong co cau hinh Nginx can khoi phuc."
  fi

  if [ "$r9_stopped" = "1" ]; then
    docker start "$NINE_ROUTER_CONTAINER" >/dev/null || true
  fi

  rm -rf "$tmp_dir"
  log_ok "HOAN TAT KHOI PHUC DU LIEU! Hay chay muc 1 (build web) va muc 5 (9router start) neu container chua chay."
}

manage_full_backup_menu() {
  local sub="${1:-}"
  local arg="${2:-}"

  if [ -z "$sub" ]; then
    echo ""
    echo "+------------------------------------------------------------------+"
    echo "|       SAO LUU & KHOI PHUC TOAN BO HE THONG (CHUYEN SERVER)       |"
    echo "+------------------------------------------------------------------+"
    echo "|  1) Sao luu TRON BO he thong thanh 1 file .tar.gz  (backup)      |"
    echo "|  2) Khoi phuc TRON BO tu file .tar.gz              (restore)     |"
    echo "|  3) Liet ke cac file backup hien co                (list)        |"
    echo "|  0) Quay lai / Thoat                                             |"
    echo "+------------------------------------------------------------------+"
    read -rp "-> Chon thao tac (1-3 / 0): " sub
  fi

  case "$sub" in
    1|backup|export)  run_full_backup ;;
    2|restore|import) run_full_restore "$arg" ;;
    3|list|ls)
      mkdir -p "$FULL_BACKUP_DIR"
      log_info "Danh sach file backup trong $FULL_BACKUP_DIR:"
      ls -lh "$FULL_BACKUP_DIR"/*.tar.gz 2>/dev/null || echo "  (Chua co file backup nao)"
      ;;
    0|exit|quit)      log_info "Da thoat menu Backup/Restore." ;;
    *)
      log_err "Lenh khong hop le: '$sub'"
      return 1
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  manage_full_backup_menu "$@"
fi
