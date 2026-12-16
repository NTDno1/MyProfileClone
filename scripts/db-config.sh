#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# MODULE 9: CAU HINH DATABASE, TAI KHOAN ADMIN & TU DONG SEED MASTER DATA
# - Ho tro chon MongoDB Local (Docker) hoac MongoDB Atlas / ngoai cho TUNG du an
# - 100% tai khoan, mat khau & STORAGE_API_KEY do nguoi dung tu nhap (KHONG tu set)
# - Tu dong test ket noi & chay scripts/db-seed.js tao collections, indexes & master data
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=mongo-manager.sh
source "$SCRIPT_DIR/mongo-manager.sh"

SEED_DEPS_DIR="$REPO_DIR/scripts/.seed-deps"

# Runs scripts/db-seed.js via bio-link:latest image (instant) or cached node:20-alpine runner
run_db_seed() {
  local project="$1"
  local env_file="$2"
  local force_auth="${3:-false}"

  ensure_docker_available
  docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  log_info "Dang kiem tra ket noi & tu dong khoi tao Collections, Indexes, Master Data cho '${project}'..."

  if docker image inspect bio-link:latest >/dev/null 2>&1; then
    docker run --rm \
      --network "$NETWORK_NAME" \
      --env-file "$env_file" \
      -e "SEED_PROJECT=${project}" \
      -e "FORCE_RESET_AUTH=${force_auth}" \
      -e "BIO_CONFIG_FILE=/bio-data/config.json" \
      -e "NODE_PATH=/app/node_modules" \
      -v "$REPO_DIR/scripts:/scripts:ro" \
      -v "$BIOLINK_DATA_DIR:/bio-data:ro" \
      bio-link:latest \
      node /scripts/db-seed.js
  else
    mkdir -p "$SEED_DEPS_DIR"
    if [ ! -d "$SEED_DEPS_DIR/node_modules/mongodb" ]; then
      log_info "Dang chuan bi driver 'mongodb' tam thoi trong container node:20-alpine (chi 1 lan dau)..."
      docker run --rm \
        -v "$SEED_DEPS_DIR:/deps" \
        -w /deps \
        node:20-alpine \
        sh -c 'npm init -y >/dev/null 2>&1 && npm install --no-audit --no-fund mongodb@6 >/dev/null'
    fi
    docker run --rm \
      --network "$NETWORK_NAME" \
      --env-file "$env_file" \
      -e "SEED_PROJECT=${project}" \
      -e "FORCE_RESET_AUTH=${force_auth}" \
      -e "BIO_CONFIG_FILE=/bio-data/config.json" \
      -e "NODE_PATH=/deps/node_modules" \
      -v "$REPO_DIR/scripts:/scripts:ro" \
      -v "$SEED_DEPS_DIR:/deps:ro" \
      -v "$BIOLINK_DATA_DIR:/bio-data:ro" \
      node:20-alpine \
      node /scripts/db-seed.js
  fi
}

# Interactive DB source selector for a single project
# Sets globals: SELECTED_MONGO_URI, SELECTED_MONGO_DB
select_db_for_project() {
  local project="$1"
  local display_name="$2"
  local env_file="$3"
  local example_db="$4"

  local cur_uri cur_db
  cur_uri="$(read_env_val "$env_file" "MONGODB_URI" "")"
  cur_db="$(read_env_val "$env_file" "MONGODB_DB" "")"

  echo ""
  echo "------------------------------------------------------------------"
  log_info "CHON DATABASE CHO DU AN: ${display_name}"
  echo "------------------------------------------------------------------"

  if [ -n "$cur_uri" ] && [ -n "$cur_db" ]; then
    echo "  Database hien tai: ${cur_db} (URI da duoc cau hinh trong ${env_file})"
    read -rp "  -> Giu nguyen cau hinh Database nay? (y/n): " keep_db
    if [[ "$keep_db" =~ ^[Yy]$ ]]; then
      SELECTED_MONGO_URI="$cur_uri"
      SELECTED_MONGO_DB="$cur_db"
      return 0
    fi
  fi

  echo "  Chon nguon MongoDB cho ${display_name}:"
  echo "    1) MongoDB Local (Docker tren VPS nay - khuyen dung de doc lap)"
  echo "    2) MongoDB ngoai / MongoDB Atlas (nhap URI thu cong)"

  local src_opt=""
  while true; do
    read -rp "  -> Lua chon (1 / 2): " src_opt
    if [ "$src_opt" = "1" ] || [ "$src_opt" = "2" ]; then
      break
    fi
    log_warn "Vui long chon 1 hoac 2."
  done

  if [ "$src_opt" = "1" ]; then
    # Ensure local Docker MongoDB is running
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${MONGO_CONTAINER}$"; then
      log_warn "Container '${MONGO_CONTAINER}' hien chua chay!"
      read -rp "  -> Ban co muon cai dat / bat MongoDB Docker ngay bay gio khong? (y/n): " start_now
      if [[ "$start_now" =~ ^[Yy]$ ]]; then
        start_mongo
      else
        log_err "Khong the ket noi MongoDB Local khi container '${MONGO_CONTAINER}' chua chay."
        return 1
      fi
    fi

    prompt_nonempty SELECTED_MONGO_DB "ten Database cho ${display_name} (VD: ${example_db})" "$cur_db"

    echo ""
    echo "  Chon tai khoan ket noi MongoDB Local cho ${display_name}:"
    echo "    1) Tao User rieng chi dung cho Database '${SELECTED_MONGO_DB}' (KHUYEN DUNG)"
    echo "    2) Dung tai khoan Root cua MongoDB Local"
    local acct_opt=""
    read -rp "  -> Lua chon (1 / 2): " acct_opt

    if [ "$acct_opt" = "2" ]; then
      local ru rp ru_enc rp_enc
      ru="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_USERNAME" "")"
      rp="$(read_env_val "$MONGO_ENV" "MONGO_INITDB_ROOT_PASSWORD" "")"
      if [ -z "$ru" ] || [ -z "$rp" ]; then
        log_err "Khong tim thay thong tin root trong $MONGO_ENV."
        return 1
      fi
      ru_enc="$(url_encode "$ru")"
      rp_enc="$(url_encode "$rp")"
      SELECTED_MONGO_URI="mongodb://${ru_enc}:${rp_enc}@mongodb:27017/${SELECTED_MONGO_DB}?authSource=admin"
    else
      local db_user db_pass db_user_enc db_pass_enc grant_mon="0"
      prompt_nonempty db_user "ten User MongoDB cho '${SELECTED_MONGO_DB}' (VD: ${project}_user)" ""
      prompt_secret_confirm db_pass "Mat khau User MongoDB '${db_user}'" ""
      if [ "$project" = "pofology" ]; then
        read -rp "  -> Cap quyen doc thong ke cum cho tinh nang Mongo Monitor cua pofology? (y/n): " mon_q
        [[ "$mon_q" =~ ^[Yy]$ ]] && grant_mon="1"
      fi
      create_mongo_db_user "$SELECTED_MONGO_DB" "$db_user" "$db_pass" "$grant_mon"
      db_user_enc="$(url_encode "$db_user")"
      db_pass_enc="$(url_encode "$db_pass")"
      SELECTED_MONGO_URI="mongodb://${db_user_enc}:${db_pass_enc}@mongodb:27017/${SELECTED_MONGO_DB}?authSource=${SELECTED_MONGO_DB}"
    fi
  else
    # External / Atlas URI
    local ext_uri=""
    while true; do
      prompt_secret_confirm ext_uri "chuoi ket noi MONGODB_URI (mongodb:// hoac mongodb+srv://)" ""
      if [[ "$ext_uri" == mongodb://* ]] || [[ "$ext_uri" == mongodb+srv://* ]]; then
        break
      fi
      log_warn "URI khong hop le! Phai bat dau bang 'mongodb://' hoac 'mongodb+srv://'."
    done
    prompt_nonempty SELECTED_MONGO_DB "ten Database cho ${display_name} (VD: ${example_db})" "$cur_db"
    SELECTED_MONGO_URI="$ext_uri"
  fi
}

configure_pofology_db_and_auth() {
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|      CAU HINH DB & TAI KHOAN: DATNGUYENTIEN (POFOLOGY :3000)     |"
  echo "+------------------------------------------------------------------+"

  select_db_for_project "pofology" "datnguyentien (pofology)" "$POFOLOGY_ENV" "pofology_db"

  local cur_adm_u cur_adm_p cur_tok cur_tg_tok cur_tg_chat
  cur_adm_u="$(read_env_val "$POFOLOGY_ENV" "ADMIN_USERNAME" "")"
  cur_adm_p="$(read_env_val "$POFOLOGY_ENV" "ADMIN_PASSWORD" "")"
  cur_tok="$(read_env_val "$POFOLOGY_ENV" "ADMIN_TOKEN_SECRET" "")"
  cur_tg_tok="$(read_env_val "$POFOLOGY_ENV" "TELEGRAM_BOT_TOKEN" "")"
  cur_tg_chat="$(read_env_val "$POFOLOGY_ENV" "TELEGRAM_CHAT_ID" "")"

  echo ""
  log_info "Thiet lap tai khoan quan tri Admin cho datnguyentien (nguoi dung tu quyet dinh):"
  local adm_u adm_p adm_tok
  prompt_nonempty adm_u "Admin Username cho datnguyentien" "$cur_adm_u"
  prompt_secret_confirm adm_p "Admin Password cho datnguyentien" "$cur_adm_p"
  prompt_crypto_secret adm_tok "ADMIN_TOKEN_SECRET (datnguyentien)" "$cur_tok" 32

  echo ""
  read -rp "  -> Ban co muon cau hinh Telegram Bot canh bao Mongo Monitor khong? (y/n): " do_tg
  local tg_tok="$cur_tg_tok" tg_chat="$cur_tg_chat"
  if [[ "$do_tg" =~ ^[Yy]$ ]]; then
    prompt_nonempty tg_tok "TELEGRAM_BOT_TOKEN" "$cur_tg_tok"
    prompt_nonempty tg_chat "TELEGRAM_CHAT_ID" "$cur_tg_chat"
  fi

  upsert_env_file "$POFOLOGY_ENV" "MONGODB_URI" "$SELECTED_MONGO_URI"
  upsert_env_file "$POFOLOGY_ENV" "MONGODB_DB" "$SELECTED_MONGO_DB"
  upsert_env_file "$POFOLOGY_ENV" "ADMIN_USERNAME" "$adm_u"
  upsert_env_file "$POFOLOGY_ENV" "ADMIN_PASSWORD" "$adm_p"
  upsert_env_file "$POFOLOGY_ENV" "ADMIN_TOKEN_SECRET" "$adm_tok"
  upsert_env_file "$POFOLOGY_ENV" "TELEGRAM_BOT_TOKEN" "$tg_tok"
  upsert_env_file "$POFOLOGY_ENV" "TELEGRAM_CHAT_ID" "$tg_chat"
  chmod 600 "$POFOLOGY_ENV"
  log_ok "Da luu cau hinh datnguyentien vao $POFOLOGY_ENV (chmod 600)."

  run_db_seed "pofology" "$POFOLOGY_ENV" "false"
}

configure_biolink_db_and_auth() {
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|        CAU HINH DB & TAI KHOAN: BIO-LINK (NA2HAND :3005)         |"
  echo "+------------------------------------------------------------------+"

  select_db_for_project "bio-link" "bio-link (na2hand)" "$BIOLINK_ENV" "na2hand_shop"

  local cur_adm_u cur_adm_p cur_tok
  cur_adm_u="$(read_env_val "$BIOLINK_ENV" "ADMIN_USERNAME" "")"
  cur_adm_p="$(read_env_val "$BIOLINK_ENV" "ADMIN_PASSWORD" "")"
  cur_tok="$(read_env_val "$BIOLINK_ENV" "ADMIN_TOKEN_SECRET" "")"

  echo ""
  log_info "Thiet lap tai khoan quan tri dung chung (/admin, /shop-admin, /affiliate-admin):"
  local adm_u adm_p adm_tok
  prompt_nonempty adm_u "Admin Username cho bio-link" "$cur_adm_u"
  prompt_secret_confirm adm_p "Admin Password cho bio-link" "$cur_adm_p"
  prompt_crypto_secret adm_tok "ADMIN_TOKEN_SECRET (bio-link)" "$cur_tok" 32

  upsert_env_file "$BIOLINK_ENV" "MONGODB_URI" "$SELECTED_MONGO_URI"
  upsert_env_file "$BIOLINK_ENV" "MONGODB_DB" "$SELECTED_MONGO_DB"
  upsert_env_file "$BIOLINK_ENV" "MONGODB_FORCE_ENV" "true"
  upsert_env_file "$BIOLINK_ENV" "ADMIN_USERNAME" "$adm_u"
  upsert_env_file "$BIOLINK_ENV" "ADMIN_PASSWORD" "$adm_p"
  upsert_env_file "$BIOLINK_ENV" "ADMIN_FORCE_ENV" "true"
  upsert_env_file "$BIOLINK_ENV" "ADMIN_TOKEN_SECRET" "$adm_tok"
  chmod 600 "$BIOLINK_ENV"

  # Sync bio-link/data/mongo-settings.json cleanly so legacy file never points to an old DB
  mkdir -p "$BIOLINK_DATA_DIR"
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg uri "$SELECTED_MONGO_URI" --arg dbName "$SELECTED_MONGO_DB" \
      '{uri: $uri, dbName: $dbName}' > "$BIOLINK_DATA_DIR/mongo-settings.json"
    chmod 600 "$BIOLINK_DATA_DIR/mongo-settings.json"
  fi

  log_ok "Da luu cau hinh bio-link vao $BIOLINK_ENV (chmod 600)."

  # Ask whether to update admin_auth if DB already has an existing admin_auth doc
  local force_auth="true"
  run_db_seed "bio-link" "$BIOLINK_ENV" "$force_auth"
}

configure_storage_key_interactive() {
  local cur_key
  cur_key="$(read_env_val "$DEPLOY_ENV_FILE" "STORAGE_API_KEY" "")"
  echo ""
  log_info "Cau hinh khoa STORAGE_API_KEY dung chung cho file-storage, pofology & bio-link:"
  local new_key
  prompt_secret_confirm new_key "STORAGE_API_KEY" "$cur_key"
  upsert_env_file "$DEPLOY_ENV_FILE" "STORAGE_API_KEY" "$new_key"
  log_ok "Da luu STORAGE_API_KEY vao $DEPLOY_ENV_FILE (chmod 600)."
}

manage_db_config_menu() {
  local sub="${1:-}"

  if [ -z "$sub" ]; then
    echo ""
    echo "+------------------------------------------------------------------+"
    echo "|      CAU HINH DATABASE, TAI KHOAN & SEED MASTER DATA DU AN       |"
    echo "+------------------------------------------------------------------+"
    echo "  Trang thai cau hinh hien tai:"
    echo "    - STORAGE_API_KEY : $([ -n "$(read_env_val "$DEPLOY_ENV_FILE" "STORAGE_API_KEY" "")" ] && echo "[DA CAU HINH]" || echo "[CHUA CAU HINH]")"
    echo "    - datnguyentien   : DB=$(read_env_val "$POFOLOGY_ENV" "MONGODB_DB" "<chua dat>")"
    echo "    - bio-link        : DB=$(read_env_val "$BIOLINK_ENV" "MONGODB_DB" "<chua dat>")"
    echo "+------------------------------------------------------------------+"
    echo "|  1) Cau hinh TAT CA (STORAGE_API_KEY + datnguyentien + bio-link) |"
    echo "|  2) Chi cau hinh DB & Admin cho datnguyentien (pofology)         |"
    echo "|  3) Chi cau hinh DB & Admin cho bio-link (na2hand)               |"
    echo "|  4) Chi doi STORAGE_API_KEY dung chung                           |"
    echo "|  5) Chi chay lai Seed Collections/Indexes/Master Data (an toan)  |"
    echo "|  0) Quay lai / Thoat                                             |"
    echo "+------------------------------------------------------------------+"
    read -rp "-> Chon thao tac (1-5 / 0): " sub
  fi

  case "$sub" in
    1|all)
      configure_storage_key_interactive
      configure_pofology_db_and_auth
      configure_biolink_db_and_auth
      ;;
    2|pofology|datnguyentien)
      ensure_storage_api_key
      configure_pofology_db_and_auth
      ;;
    3|bio-link|biolink|na2hand)
      ensure_storage_api_key
      configure_biolink_db_and_auth
      ;;
    4|storage-key)
      configure_storage_key_interactive
      ;;
    5|seed)
      if [ -f "$POFOLOGY_ENV" ]; then
        run_db_seed "pofology" "$POFOLOGY_ENV" "false"
      else
        log_warn "Chua co $POFOLOGY_ENV -> bo qua seed pofology."
      fi
      if [ -f "$BIOLINK_ENV" ]; then
        run_db_seed "bio-link" "$BIOLINK_ENV" "false"
      else
        log_warn "Chua co $BIOLINK_ENV -> bo qua seed bio-link."
      fi
      ;;
    0|exit|quit)
      log_info "Da thoat cau hinh DB."
      ;;
    *)
      log_err "Lua chon khong hop le: '$sub'"
      return 1
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  manage_db_config_menu "$@"
fi
