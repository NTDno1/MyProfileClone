#!/usr/bin/env bash
# ==============================================================================
# COMMON HELPERS FOR MYPROFILECLONE VPS DEPLOY MANAGER (PURE ASCII)
# Sourced by deploy.sh and all scripts/*.sh modules.
# ==============================================================================

if [ -n "${_MYPROFILE_COMMON_LOADED:-}" ]; then
  return 0
fi
_MYPROFILE_COMMON_LOADED=1

_COMMON_SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
REPO_DIR="${REPO_DIR:-$(cd "$(dirname "$_COMMON_SELF")/.." && pwd)}"
NETWORK_NAME="${NETWORK_NAME:-profile-net}"

# Shared paths
DEPLOY_ENV_FILE="$REPO_DIR/.deploy.env"
STORAGE_DIR="$REPO_DIR/storage-data"
FULL_BACKUP_DIR="$REPO_DIR/backups"
BACKUP_TMP_DIR="/tmp/myprofile_deploy_backup"

# Project env & data paths
POFOLOGY_ENV="$REPO_DIR/pofology/.env"
POFOLOGY_DATA_DIR="$REPO_DIR/pofology/data"
BIOLINK_ENV="$REPO_DIR/bio-link/.env"
BIOLINK_DATA_DIR="$REPO_DIR/bio-link/data"
BIOLINK_UPLOADS_DIR="$REPO_DIR/bio-link/uploads"

# MongoDB Docker paths
MONGO_CONTAINER="mongodb"
MONGO_ENV="$REPO_DIR/mongodb.env"
MONGO_DATA_DIR="$REPO_DIR/mongo-data"
MONGO_CONFIG_DIR="$REPO_DIR/mongo-configdb"
MONGO_BACKUP_DIR="$REPO_DIR/mongo-backups"

# 9Router paths
NINE_ROUTER_CONTAINER="9router"
NINE_ROUTER_DIR="$REPO_DIR/9router"
NINE_ROUTER_DATA_DIR="$NINE_ROUTER_DIR/data"
NINE_ROUTER_BACKUP_DIR="$NINE_ROUTER_DIR/backups"
NINE_ROUTER_ENV="$NINE_ROUTER_DIR/.env"
NINE_ROUTER_ENV_EXAMPLE="$NINE_ROUTER_DIR/.env.example"

# ANSI Colors (ASCII safe)
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { echo -e "${CYAN}[INFO]${NC} $1"; }
log_ok()   { echo -e "${GREEN}[OK]${NC}   $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_err()  { echo -e "${RED}[ERR]${NC}  $1"; }

# Run privileged command safely whether logged in as root or sudoer
run_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    log_err "Can quyen root hoac sudo de chay lenh: $*"
    return 1
  fi
}

require_root_or_sudo() {
  if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
    log_err "Vui long chay script voi quyen root hoac cai sudo!"
    return 1
  fi
  return 0
}

gen_random_hex() {
  local bytes="${1:-32}"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$bytes"
  else
    od -An -N "$bytes" -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# Read raw value of KEY=VALUE from an env file (preserves special chars)
read_env_val() {
  local file="$1"
  local key="$2"
  local fallback="${3:-}"
  if [ -f "$file" ]; then
    local line
    line="$(grep -E "^${key}=" "$file" | tail -n 1 || true)"
    if [ -n "$line" ]; then
      local val="${line#*=}"
      val="${val%$'\r'}"
      # Strip matching surrounding single or double quotes if present
      if [[ "$val" == \"*\" && "$val" == *\" ]]; then
        val="${val:1:${#val}-2}"
      elif [[ "$val" == \'*\' && "$val" == *\' ]]; then
        val="${val:1:${#val}-2}"
      fi
      if [ -n "$val" ]; then
        printf '%s\n' "$val"
        return 0
      fi
    fi
  fi
  printf '%s\n' "$fallback"
}

# Safely update or append KEY=VALUE in env file (handles /, &, |, $, @, : cleanly)
upsert_env_file() {
  local file="$1"
  local key="$2"
  local val="$3"
  local dir
  dir="$(dirname "$file")"
  mkdir -p "$dir"
  touch "$file"
  chmod 600 "$file"

  local tmp
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$val" '
    BEGIN { found = 0 }
    index($0, k "=") == 1 {
      print k "=" v
      found = 1
      next
    }
    { print }
    END {
      if (!found) print k "=" v
    }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
  chmod 600 "$file"
}

# URL-encode string for safe use inside MongoDB URIs (handles @ : / ? # % + & ! etc.)
url_encode() {
  local raw="$1"
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$raw" | jq -sRr @uri
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""), end="")' "$raw"
    return 0
  fi
  # Pure bash ASCII fallback
  local LC_ALL=C i c out=""
  for ((i = 0; i < ${#raw}; i++)); do
    c="${raw:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) out+="$c" ;;
      *) printf -v c '%%%02X' "'$c"; out+="$c" ;;
    esac
  done
  printf '%s' "$out"
}

# Prompt user for a non-empty plain text value (never auto-sets secrets)
# Usage: prompt_nonempty VAR_NAME "Prompt label" ["existing_val"]
prompt_nonempty() {
  local __var="$1"
  local __label="$2"
  local __existing="${3:-}"
  local __input=""

  if [ -n "$__existing" ]; then
    echo "  Gia tri hien tai cua ${__label}: ${__existing}"
    read -rp "  -> Giu nguyen gia tri nay? (y/n): " __keep
    if [[ "$__keep" =~ ^[Yy]$ ]]; then
      printf -v "$__var" '%s' "$__existing"
      return 0
    fi
  fi

  while true; do
    read -rp "  -> Nhap ${__label}: " __input
    __input="${__input%$'\r'}"
    # Trim leading/trailing whitespace
    __input="$(printf '%s' "$__input" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ -n "$__input" ]; then
      printf -v "$__var" '%s' "$__input"
      return 0
    fi
    log_warn "Khong duoc de trong! Vui long nhap ${__label}."
  done
}

# Prompt user for a secret/password with hidden input + 2x confirmation (NEVER auto-generated)
# Usage: prompt_secret_confirm VAR_NAME "Secret label" ["existing_val"]
prompt_secret_confirm() {
  local __var="$1"
  local __label="$2"
  local __existing="${3:-}"
  local __p1="" __p2=""

  if [ -n "$__existing" ]; then
    echo "  ${__label}: [da cau hinh trong .env]"
    read -rp "  -> Giu nguyen ${__label} hien tai? (y/n): " __keep
    if [[ "$__keep" =~ ^[Yy]$ ]]; then
      printf -v "$__var" '%s' "$__existing"
      return 0
    fi
  fi

  while true; do
    read -rsp "  -> Nhap ${__label} (an ky tu): " __p1
    echo ""
    __p1="${__p1%$'\r'}"
    if [ -z "$__p1" ]; then
      log_warn "${__label} khong duoc de trong! Vui long nhap lai."
      continue
    fi
    read -rsp "  -> Xac nhan lai ${__label}: " __p2
    echo ""
    __p2="${__p2%$'\r'}"
    if [ "$__p1" != "$__p2" ]; then
      log_warn "Hai lan nhap khong khop! Vui long thu lai."
      continue
    fi
    printf -v "$__var" '%s' "$__p1"
    return 0
  done
}

# Prompt user for an internal cryptographic signing secret (explicit choice: manual or random hex)
# Usage: prompt_crypto_secret VAR_NAME "Secret label" ["existing_val"] [hex_bytes]
prompt_crypto_secret() {
  local __var="$1"
  local __label="$2"
  local __existing="${3:-}"
  local __bytes="${4:-32}"

  if [ -n "$__existing" ]; then
    echo "  ${__label}: [da cau hinh trong .env]"
    read -rp "  -> Giu nguyen ${__label} hien tai? (y/n): " __keep
    if [[ "$__keep" =~ ^[Yy]$ ]]; then
      printf -v "$__var" '%s' "$__existing"
      return 0
    fi
  fi

  echo "  Cau hinh khoa ky noi bo (${__label}):"
  echo "    1) Tu nhap chuoi bi mat theo y muon"
  echo "    2) Sinh chuoi ngau nhien manh ($(($__bytes * 2)) ky tu hex)"
  while true; do
    read -rp "  -> Chon (1 / 2): " __mode
    case "$__mode" in
      1)
        prompt_secret_confirm "$__var" "$__label" ""
        return 0
        ;;
      2)
        local __gen
        __gen="$(gen_random_hex "$__bytes")"
        printf -v "$__var" '%s' "$__gen"
        log_ok "Da sinh ${__label} ngau nhien theo yeu cau."
        return 0
        ;;
      *)
        log_warn "Vui long chon 1 hoac 2."
        ;;
    esac
  done
}

# Prompt for STORAGE_API_KEY if not configured in .deploy.env (NEVER silently hardcoded!)
ensure_storage_api_key() {
  local current=""
  current="$(read_env_val "$DEPLOY_ENV_FILE" "STORAGE_API_KEY" "")"
  if [ -n "$current" ]; then
    STORAGE_API_KEY="$current"
    return 0
  fi
  echo ""
  log_warn "Chua cau hinh STORAGE_API_KEY (khoa bao ve container file-storage dung chung)."
  log_info "Ban can tu dat mot chuoi bi mat (VD: my_secret_storage_key_2026) - he thong khong tu set."
  prompt_secret_confirm STORAGE_API_KEY "STORAGE_API_KEY" ""
  upsert_env_file "$DEPLOY_ENV_FILE" "STORAGE_API_KEY" "$STORAGE_API_KEY"
  log_ok "Da luu STORAGE_API_KEY vao $DEPLOY_ENV_FILE (chmod 600)."
}

get_public_ip() {
  local ip=""
  for url in "https://api.ipify.org" "https://ifconfig.me/ip" "https://icanhazip.com"; do
    ip="$(curl -4fsS --max-time 5 "$url" 2>/dev/null | tr -d ' \r\n' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "$ip"
      return 0
    fi
  done
  hostname -I 2>/dev/null | awk '{print $1}' || echo ""
}

get_total_ram_mb() {
  awk '/MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo "1024"
}

ensure_docker_available() {
  if ! command -v docker >/dev/null 2>&1; then
    log_err "Docker chua duoc cai dat! Hay chay muc 7 (Cai dat moi truong VPS) truoc."
    return 1
  fi
  if ! docker info >/dev/null 2>&1; then
    log_warn "Docker daemon chua chay -> dang thu bat docker.service..."
    run_root systemctl start docker >/dev/null 2>&1 || true
    sleep 2
    if ! docker info >/dev/null 2>&1; then
      log_err "Khong the ket noi Docker daemon. Kiem tra: systemctl status docker"
      return 1
    fi
  fi
  return 0
}

wait_for_http() {
  local name="$1"
  local url="$2"
  local retries="${3:-25}"
  log_info "Dang kiem tra phan hoi HTTP cua $name ($url)..."
  for ((i = 1; i <= retries; i++)); do
    local code
    code="$(curl -s -o /dev/null -w "%{http_code}" --max-time 3 "$url" 2>/dev/null || echo "000")"
    if [ "$code" = "200" ] || [ "$code" = "301" ] || [ "$code" = "302" ] || [ "$code" = "307" ] || [ "$code" = "308" ]; then
      log_ok "$name da san sang phuc vu! (HTTP $code)"
      return 0
    fi
    sleep 1
  done
  log_warn "$name chua phan hoi sau ${retries}s, kiem tra log bang: docker logs --tail 30 $name"
  return 1
}

container_state_label() {
  local cname="$1"
  if ! command -v docker >/dev/null 2>&1; then
    echo -e "${YELLOW}[NO DOCKER] Chua cai Docker${NC}"
    return 0
  fi
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${cname}$"; then
    echo -e "${GREEN}[RUNNING] Dang hoat dong${NC}"
  elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${cname}$"; then
    echo -e "${YELLOW}[STOPPED] Da tat (giu nguyen data)${NC}"
  else
    echo -e "${RED}[NOT INSTALLED] Chua khoi tao${NC}"
  fi
}

install_global_shortcut() {
  chmod +x "$REPO_DIR/deploy.sh" 2>/dev/null || true
  chmod +x "$REPO_DIR/clean-server.sh" 2>/dev/null || true
  chmod +x "$REPO_DIR/scripts/"*.sh 2>/dev/null || true
  if [ -w /usr/local/bin ]; then
    ln -sf "$REPO_DIR/deploy.sh" /usr/local/bin/deploy.sh 2>/dev/null || true
    ln -sf "$REPO_DIR/deploy.sh" /usr/local/bin/deploy 2>/dev/null || true
    ln -sf "$REPO_DIR/clean-server.sh" /usr/local/bin/clean-vps 2>/dev/null || true
  fi
}
