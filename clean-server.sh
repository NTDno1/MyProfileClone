#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# SCRIPT DON DEP RAC & TOI UU DUNG LUONG VPS (UBUNTU + DOCKER) - PURE ASCII
# An toan 100% cho cac container chinh (portfolio, bio-link, file-storage,
# mongodb, 9router) va toan bo du lieu nguoi dung (*.env, storage-data,
# pofology/data, bio-link/data, mongo-data, 9router/data, backups, SSL, Nginx, Swap).
# ==============================================================================

SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
REPO_DIR="$(cd "$(dirname "$SELF_PATH")" && pwd)"

GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_step() { echo -e "${CYAN}[STEP]${NC} $1"; }
log_done() { echo -e "${GREEN}[OK]${NC}   $1"; }

echo ""
echo "+------------------------------------------------------------------+"
echo "|        DON DEP FILE RAC & TOI UU DUNG LUONG SERVER VPS           |"
echo "+------------------------------------------------------------------+"

BEFORE_KB=$(df -k / | awk 'NR==2 {print $3}')
BEFORE_HUMAN=$(df -h / | awk 'NR==2 {printf "Da dung: %s / %s (%s) -- Con trong: %s", $3, $2, $5, $4}')
echo -e "${YELLOW}[INFO] Truoc khi don:${NC} $BEFORE_HUMAN"
echo "------------------------------------------------------------------"

# 1. Bao ve 3 container web chinh (khong tu bat 9router/mongodb neu nguoi dung chu dong tat)
log_step "1/8. Dam bao 3 container web (file-storage, bio-link, portfolio) duoc giu nguyen..."
for cname in file-storage bio-link portfolio; do
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${cname}$"; then
    docker start "$cname" >/dev/null 2>&1 || true
  fi
done
if command -v pm2 >/dev/null 2>&1; then
  if [ "$(pm2 jlist 2>/dev/null || echo '[]')" = "[]" ]; then
    pm2 kill >/dev/null 2>&1 || true
  fi
fi

# 2. Don Docker BuildKit Cache, Container da dung (tru container gan nhan keep=true nhu 9router & mongodb)
log_step "2/8. Xoa Docker Build Cache, Image rac & Container rac (bao ve 9router & mongodb)..."
docker container prune -f --filter "label!=keep=true" >/dev/null 2>&1 || true
docker image prune -f >/dev/null 2>&1 || true
docker builder prune -af >/dev/null 2>&1 || true
docker buildx prune -af >/dev/null 2>&1 || true
docker network prune -f >/dev/null 2>&1 || true

if [ -d /var/lib/docker/containers ]; then
  find /var/lib/docker/containers -name "*-json.log" -type f -exec truncate -s 0 {} + 2>/dev/null || true
fi

if [ ! -f /etc/docker/daemon.json ]; then
  mkdir -p /etc/docker
  cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "2"
  }
}
EOF
fi
log_done "Da don sach Docker Build Cache & Container rac (giu nguyen image cua container keep=true)."

# 3. Don Systemd Journal Logs & khoa tran 40MB
log_step "3/8. Thu gon Systemd Journal Logs (/var/log/journal) & khoa tran 40MB..."
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/99-size-limit.conf <<'EOF'
[Journal]
SystemMaxUse=40M
SystemMaxFileSize=10M
MaxRetentionSec=5day
EOF
systemctl restart systemd-journald >/dev/null 2>&1 || true
journalctl --vacuum-size=30M >/dev/null 2>&1 || true
journalctl --vacuum-time=3d >/dev/null 2>&1 || true
log_done "Da thu gon Journal Logs."

# 4. Don file log xoay vong va lam rong log bi phinh
log_step "4/8. Xoa log he thong cu (*.gz, *.1) va lam rong log dang phinh lon..."
find /var/log -type f \( -name "*.gz" -o -name "*.1" -o -name "*.2" -o -name "*.old" -o -name "*.xz" \) -delete 2>/dev/null || true
for lf in /var/log/syslog /var/log/kern.log /var/log/auth.log /var/log/ufw.log /var/log/btmp /var/log/wtmp /var/log/dpkg.log /var/log/apt/term.log; do
  if [ -f "$lf" ]; then
    truncate -s 0 "$lf" 2>/dev/null || true
  fi
done
find /var/log/nginx -type f -name "*.log" -size +10M -exec truncate -s 0 {} + 2>/dev/null || true
log_done "Da lam sach /var/log."

# 5. Xoa thu muc trung lap & node_modules/.next thua ngoai Docker
log_step "5/8. Xoa node_modules/.next thua ngoai Docker..."
if [ "$REPO_DIR" != "/root/MyProfileClone" ] && [ -d /root/MyProfileClone ] && [ -d "$REPO_DIR" ]; then
  rm -rf /root/MyProfileClone
fi
rm -rf "$REPO_DIR/pofology/node_modules" \
       "$REPO_DIR/pofology/.next" \
       "$REPO_DIR/bio-link/node_modules" \
       "$REPO_DIR/bio-link/browser-tools/playwright-sync/node_modules" 2>/dev/null || true
log_done "Da xoa thu vien thua tren host."

# 6. Xoa bo nho dem npm / yarn / cache / tmp
log_step "6/8. Don cache (/root/.npm, /root/.yarn, /root/.cache, /tmp)..."
rm -rf /root/.npm /root/.yarn /root/.cache /root/.node-gyp /root/config.json.bak 2>/dev/null || true
rm -rf /tmp/myprofile_deploy_backup /tmp/cfg.bak /tmp/npm-* /tmp/yarn-* /tmp/v8-* 2>/dev/null || true
find /tmp -mindepth 1 -maxdepth 1 -mtime +1 -exec rm -rf {} + 2>/dev/null || true
log_done "Da don sach cache nguoi dung & /tmp."

# 7. Don goi APT du thua & cache .deb
log_step "7/8. Don dep APT cache & cac goi he thong du thua..."
export DEBIAN_FRONTEND=noninteractive
apt-get autoremove --purge -y >/dev/null 2>&1 || true
apt-get autoclean -y >/dev/null 2>&1 || true
apt-get clean >/dev/null 2>&1 || true
rm -rf /var/cache/apt/archives/*.deb /var/cache/apt/archives/partial/* 2>/dev/null || true
if command -v snap >/dev/null 2>&1; then
  snap list --all 2>/dev/null | awk '/disabled/{print $1, $3}' | while read -r snapname revision; do
    [ -n "$snapname" ] && snap remove "$snapname" --revision="$revision" >/dev/null 2>&1 || true
  done
  rm -rf /var/lib/snapd/cache/* 2>/dev/null || true
fi
log_done "Da don sach APT & goi thua."

# 8. Nen gon .git & cai dat lenh tat `clean-vps`
log_step "8/8. Toi uu thu muc .git va cai dat lenh nhanh 'clean-vps'..."
if [ -d "$REPO_DIR/.git" ]; then
  git -C "$REPO_DIR" gc --prune=now --quiet >/dev/null 2>&1 || true
fi
chmod +x "$REPO_DIR/clean-server.sh" 2>/dev/null || true
ln -sf "$REPO_DIR/clean-server.sh" /usr/local/bin/clean-vps 2>/dev/null || true
sync

AFTER_KB=$(df -k / | awk 'NR==2 {print $3}')
AFTER_HUMAN=$(df -h / | awk 'NR==2 {printf "Da dung: %s / %s (%s) -- Con trong: %s", $3, $2, $5, $4}')
FREED_KB=$((BEFORE_KB - AFTER_KB))
if [ "$FREED_KB" -lt 0 ]; then FREED_KB=0; fi
FREED_MB=$(awk "BEGIN {printf \"%.2f\", $FREED_KB / 1024}")
FREED_GB=$(awk "BEGIN {printf \"%.2f\", $FREED_KB / 1048576}")

echo "------------------------------------------------------------------"
echo -e "${GREEN}[OK] Sau khi don :${NC} $AFTER_HUMAN"
echo -e "${GREEN}[OK] Da giai phong:${NC} ${FREED_MB} MB (~${FREED_GB} GB) dung luong o cung!"
echo "=================================================================="
docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
