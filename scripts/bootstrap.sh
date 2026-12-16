#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# MODULE 7: BOOTSTRAP MOI TRUONG VPS UBUNTU MOI (PURE ASCII, IDEMPOTENT)
# Cai dat: Docker, Nginx, Certbot, UFW, Swap, Timezone, Log Rotation, Thu muc
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

install_base_packages() {
  log_info "1/7. Cap nhat APT va cai cac goi he thong can thiet..."
  export DEBIAN_FRONTEND=noninteractive
  run_root apt-get update -y
  run_root apt-get install -y \
    ca-certificates curl gnupg lsb-release git openssl jq ufw \
    nginx certbot python3-certbot-nginx dnsutils
  run_root systemctl enable nginx >/dev/null 2>&1 || true
  run_root systemctl start nginx >/dev/null 2>&1 || true
  log_ok "Da cai dat day du Nginx, Certbot, git, curl, openssl, jq, ufw, dnsutils."
}

install_docker_engine() {
  log_info "2/7. Kiem tra & cai dat Docker Engine..."
  if command -v docker >/dev/null 2>&1; then
    log_ok "Docker da duoc cai dat san: $(docker --version)"
    run_root systemctl enable docker >/dev/null 2>&1 || true
    run_root systemctl start docker >/dev/null 2>&1 || true
    return 0
  fi

  export DEBIAN_FRONTEND=noninteractive
  local codename arch installed=0
  codename="$(. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-}" || true)"
  arch="$(dpkg --print-architecture 2>/dev/null || echo "amd64")"

  # Check whether official Docker APT repo already publishes this Ubuntu codename
  if [ -n "$codename" ] && curl -fsI --max-time 8 "https://download.docker.com/linux/ubuntu/dists/${codename}/Release" >/dev/null 2>&1; then
    log_info "Phat hien repo Docker chinh thuc cho Ubuntu '${codename}' -> dang cai docker-ce..."
    run_root install -m 0755 -d /etc/apt/keyrings
    if curl -fsSL https://download.docker.com/linux/ubuntu/gpg | run_root gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg; then
      run_root chmod a+r /etc/apt/keyrings/docker.gpg
      echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu ${codename} stable" \
        | run_root tee /etc/apt/sources.list.d/docker.list >/dev/null
      run_root apt-get update -y
      if run_root apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
        installed=1
      fi
    fi
  fi

  if [ "$installed" = "0" ]; then
    log_warn "Repo docker-ce chua ho tro codename '${codename:-unknown}' -> chuyen sang goi Ubuntu docker.io..."
    run_root rm -f /etc/apt/sources.list.d/docker.list 2>/dev/null || true
    run_root apt-get update -y
    run_root apt-get install -y docker.io
    run_root apt-get install -y docker-compose-v2 >/dev/null 2>&1 || true
    run_root apt-get install -y docker-buildx >/dev/null 2>&1 || true
  fi

  run_root systemctl enable docker >/dev/null 2>&1 || true
  run_root systemctl start docker
  log_ok "Da cai dat & khoi chay Docker: $(docker --version)"
}

configure_docker_logging() {
  log_info "3/7. Cau hinh gioi han log Docker (/etc/docker/daemon.json)..."
  run_root mkdir -p /etc/docker
  if [ ! -f /etc/docker/daemon.json ]; then
    cat <<'EOF' | run_root tee /etc/docker/daemon.json >/dev/null
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "2"
  }
}
EOF
    run_root systemctl restart docker
    log_ok "Da bat log-rotation Docker (toi da 10MB x 2 file / container)."
  else
    log_ok "Da co san /etc/docker/daemon.json (giu nguyen)."
  fi
}

configure_swap() {
  log_info "4/7. Kiem tra bo nho RAM & Swap..."
  local ram_mb existing_swap
  ram_mb="$(get_total_ram_mb)"
  existing_swap="$(swapon --show --noheadings 2>/dev/null || true)"
  echo "  RAM thuc te cua VPS: ${ram_mb} MB"

  if [ -n "$existing_swap" ]; then
    log_ok "VPS da co Swap dang hoat dong:"
    swapon --show
    return 0
  fi

  local rec_gb="2"
  if [ "$ram_mb" -le 1200 ]; then
    rec_gb="3"
  fi
  log_warn "VPS chua co Swap! Khi build Next.js tren VPS RAM <= 2GB rat de bi OOM-kill."
  echo "  Chon dung luong Swap muon tao:"
  echo "    1) 2 GB"
  echo "    2) 3 GB (khuyen dung cho VPS 1GB RAM)"
  echo "    3) 4 GB"
  echo "    0) Bo qua, khong tao Swap"
  read -rp "  -> Lua chon (mac dinh goi y ${rec_gb}GB - nhap 1/2/3/0): " swap_choice

  local swap_gb=""
  case "$swap_choice" in
    1) swap_gb="2" ;;
    2) swap_gb="3" ;;
    3) swap_gb="4" ;;
    0)
      log_warn "Da bo qua tao Swap theo yeu cau."
      return 0
      ;;
    *)
      swap_gb="$rec_gb"
      ;;
  esac

  log_info "Dang tao /swapfile (${swap_gb}GB)..."
  if ! run_root fallocate -l "${swap_gb}G" /swapfile 2>/dev/null; then
    run_root dd if=/dev/zero of=/swapfile bs=1M count="$((swap_gb * 1024))" status=progress
  fi
  run_root chmod 600 /swapfile
  run_root mkswap /swapfile >/dev/null
  run_root swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab 2>/dev/null; then
    echo '/swapfile none swap sw 0 0' | run_root tee -a /etc/fstab >/dev/null
  fi
  run_root sysctl -w vm.swappiness=20 >/dev/null 2>&1 || true
  echo 'vm.swappiness=20' | run_root tee /etc/sysctl.d/99-myprofile-swap.conf >/dev/null
  log_ok "Da kich hoat Swap ${swap_gb}GB thanh cong!"
  free -h
}

configure_timezone() {
  log_info "5/7. Thiet lap mui gio Asia/Ho_Chi_Minh (gio Viet Nam +07)..."
  if command -v timedatectl >/dev/null 2>&1; then
    run_root timedatectl set-timezone Asia/Ho_Chi_Minh 2>/dev/null || true
  else
    run_root ln -sf /usr/share/zoneinfo/Asia/Ho_Chi_Minh /etc/localtime
  fi
  log_ok "Thoi gian he thong hien tai: $(date)"
}

configure_firewall() {
  log_info "6/7. Cau hinh tuong lua UFW (mo 22, 80, 443; chan port noi bo ra ngoai)..."
  if ! command -v ufw >/dev/null 2>&1; then
    log_warn "Khong tim thay ufw, bo qua."
    return 0
  fi

  local ufw_state
  ufw_state="$(run_root ufw status 2>/dev/null | head -n 1 || true)"
  echo "  Trang thai UFW hien tai: ${ufw_state}"
  read -rp "  -> Ban co muon cau hinh & bat UFW (cho phep SSH 22, HTTP 80, HTTPS 443)? (y/n): " do_ufw
  if [[ "$do_ufw" =~ ^[Yy]$ ]]; then
    run_root ufw allow 22/tcp >/dev/null
    run_root ufw allow OpenSSH >/dev/null 2>&1 || true
    run_root ufw allow 80/tcp >/dev/null
    run_root ufw allow 443/tcp >/dev/null
    run_root ufw default deny incoming >/dev/null
    run_root ufw default allow outgoing >/dev/null
    run_root ufw --force enable >/dev/null
    log_ok "Da bat tuong lua UFW (mo 22/80/443, chan port noi bo 3000/3005/3010/20128/27017)."
  else
    log_warn "Da bo qua bat UFW."
  fi
}

prepare_project_dirs_and_network() {
  log_info "7/7. Khoi tao mang Docker '${NETWORK_NAME}' & thu muc luu tru du lieu..."
  run_root docker network create "$NETWORK_NAME" >/dev/null 2>&1 || true

  mkdir -p \
    "$STORAGE_DIR" \
    "$POFOLOGY_DATA_DIR" \
    "$BIOLINK_DATA_DIR" \
    "$BIOLINK_UPLOADS_DIR" \
    "$NINE_ROUTER_DATA_DIR" \
    "$NINE_ROUTER_BACKUP_DIR" \
    "$MONGO_DATA_DIR" \
    "$MONGO_CONFIG_DIR" \
    "$MONGO_BACKUP_DIR" \
    "$FULL_BACKUP_DIR"

  # pofology container runs as USER node (uid 1000) and writes /app/data/mongo-monitor-settings.json
  run_root chown -R 1000:1000 "$POFOLOGY_DATA_DIR" 2>/dev/null || chmod 775 "$POFOLOGY_DATA_DIR" 2>/dev/null || true

  install_global_shortcut
  log_ok "Da khoi tao xong mang Docker, thu muc du lieu va lenh tat 'deploy' / 'deploy.sh'."
}

run_bootstrap() {
  require_root_or_sudo
  echo ""
  echo "+------------------------------------------------------------------+"
  echo "|      CAI DAT DAY DU MOI TRUONG CHO VPS UBUNTU MOI (BOOTSTRAP)    |"
  echo "+------------------------------------------------------------------+"
  install_base_packages
  install_docker_engine
  configure_docker_logging
  configure_swap
  configure_timezone
  configure_firewall
  prepare_project_dirs_and_network
  echo ""
  echo "=================================================================="
  log_ok "HOAN TAT CAI DAT MOI TRUONG VPS!"
  echo "  - Docker : $(docker --version 2>/dev/null || echo N/A)"
  echo "  - Nginx  : $(nginx -v 2>&1 || echo N/A)"
  echo "  - Certbot: $(certbot --version 2>&1 || echo N/A)"
  echo "  - IP VPS : $(get_public_ip)"
  echo "=================================================================="
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  run_bootstrap "$@"
fi
