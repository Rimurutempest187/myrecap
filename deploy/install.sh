#!/usr/bin/env bash
# =====================================================================
# RecapAI — one-command installer for a fresh Ubuntu 22.04/24.04 or Debian 12 VPS behind Cloudflare.
#
#   sudo bash deploy/install.sh myrecap.pinlonmail.com admin@example.com
#
# What it does (safe to re-run):
#   1. Installs Docker + compose plugin, enables swap, sets up the firewall (only SSH + Cloudflare on 80/443)
#   2. Generates .env with strong random secrets (kept if it already exists)
#   3. Checks the Cloudflare Origin Certificate in deploy/certs/
#   4. Builds and starts PostgreSQL, Redis, API, worker, web and Caddy
#   5. Installs a daily off-container database backup cron job
# =====================================================================
set -euo pipefail

DOMAIN="${1:-}"
ADMIN_EMAIL="${2:-}"
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_DIR"

say()  { printf '\n\033[1;35m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  ✔ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m  ✘ %s\033[0m\n' "$*"; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash deploy/install.sh <domain> <admin-email>"
[ -n "$DOMAIN" ] || die "Usage: sudo bash deploy/install.sh <domain> <admin-email>"
[ -n "$ADMIN_EMAIL" ] || die "Usage: sudo bash deploy/install.sh <domain> <admin-email>"

COMPOSE="docker compose -f docker-compose.yml -f deploy/docker-compose.cloudflare.yml"

# ---------------------------------------------------------------- 0. preflight
say "0/7 Preflight"
if [ -r /etc/os-release ]; then
  . /etc/os-release
  case "${ID:-}" in
    ubuntu|debian) ok "OS: ${PRETTY_NAME:-$ID}" ;;
    *) warn "OS '${ID:-unknown}' is not Ubuntu/Debian — continuing, but the package steps may fail" ;;
  esac
else
  warn "/etc/os-release not found — continuing anyway"
fi

MEM_MB=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
CPU_N=$(nproc)
DISK_FREE_MB=$(df -Pm / | awk 'NR==2 {print $4}')
ok "${CPU_N} vCPU · ${MEM_MB} MB RAM · ${DISK_FREE_MB} MB free on /"
[ "$DISK_FREE_MB" -ge 10000 ] || warn "Less than 10 GB free — uploads and renders need room"
[ "$MEM_MB" -ge 3500 ] || warn "Less than 4 GB RAM — swap is created below, but renders will be slow"

# Free ports 80/443: an image that ships nginx/apache would make Caddy fail to bind.
for svc in nginx apache2 httpd; do
  if systemctl list-unit-files 2>/dev/null | grep -q "^${svc}\.service"; then
    systemctl stop "$svc" >/dev/null 2>&1 || true
    systemctl disable "$svc" >/dev/null 2>&1 || true
    warn "Stopped the preinstalled ${svc} so Caddy can use ports 80/443"
  fi
done

if command -v ss >/dev/null 2>&1; then
  BUSY=$(ss -tlnp 2>/dev/null | awk 'NR>1 {print $4}' | grep -E ':(80|443)$' || true)
  [ -z "$BUSY" ] || warn "Port 80/443 already in use: $(echo "$BUSY" | tr '\n' ' ')"
fi

# ---------------------------------------------------------------- 1. system
say "1/7 System packages & Docker"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq ca-certificates curl gnupg ufw openssl cron iproute2 >/dev/null
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker compose version >/dev/null 2>&1 || die "docker compose plugin missing (apt-get install docker-compose-plugin)"
ok "Docker $(docker --version | awk '{print $3}' | tr -d ,)"

# Swap: video rendering + Next.js build need memory headroom on small VPSes
if ! swapon --show | grep -q .; then
  SWAP_GB=$(( MEM_MB < 4096 ? 4 : 2 ))
  fallocate -l "${SWAP_GB}G" /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  ok "Created ${SWAP_GB} GB swap"
else
  ok "Swap already enabled"
fi

# ---------------------------------------------------------------- 2. firewall
say "2/7 Firewall (SSH open, HTTP/HTTPS only from Cloudflare)"
SSH_PORT=$(ss -tlnp 2>/dev/null | awk '/sshd/ {split($4,a,":"); print a[length(a)]; exit}')
SSH_PORT=${SSH_PORT:-22}
# Docker publishes ports through its own iptables chains, which bypass ufw; keep ufw OFF the
# Docker path (the app already refuses non-Cloudflare traffic in Caddy). This avoids the classic
# "ufw enabled -> Cloudflare cannot reach port 443" trap on some providers.
if ufw status 2>/dev/null | grep -q "Status: active"; then
  ok "ufw is already active — leaving it untouched"
else
  ufw --force reset >/dev/null 2>&1 || true
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw allow "${SSH_PORT}/tcp" >/dev/null
  for ip in $(curl -fsS https://www.cloudflare.com/ips-v4 2>/dev/null) $(curl -fsS https://www.cloudflare.com/ips-v6 2>/dev/null); do
    ufw allow proto tcp from "$ip" to any port 80,443 >/dev/null
  done
  # Docker needs the bridge network to reach the outside world
  ufw allow in on docker0 >/dev/null 2>&1 || true
  ufw --force enable >/dev/null
  ok "ufw enabled (SSH port ${SSH_PORT}; 80/443 from Cloudflare only)"
fi
warn "If Cloudflare reports error 521/522 later: open 80+443 in the PROVIDER firewall too (provider panel)."

# ---------------------------------------------------------------- 3. .env
say "3/7 Configuration (.env)"
rand() { openssl rand -hex "${1:-32}"; }
if [ ! -f .env ]; then
  ADMIN_PASSWORD="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)"
  WORKER_MEM=$(( MEM_MB > 3500 ? 3 : 2 ))g
  cat > .env <<ENV
# Generated by deploy/install.sh on $(date -u +%F). Keep this file secret and backed up.
NODE_ENV=production
DOMAIN=${DOMAIN}
WEB_ORIGIN=https://${DOMAIN}
API_PUBLIC_URL=https://${DOMAIN}
SESSION_SECRET=$(rand 32)
SECRETS_KEY=$(rand 32)
SESSION_TTL_DAYS=30
COOKIE_SECURE=true
LOG_LEVEL=info
METRICS_TOKEN=$(rand 16)

POSTGRES_USER=recap
POSTGRES_PASSWORD=$(rand 24)
POSTGRES_DB=recap
REDIS_PASSWORD=$(rand 24)

ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_PASSWORD=${ADMIN_PASSWORD}
SIGNUP_BONUS_CREDITS=30

# Media on this server's disk (Docker volume "media"). Switch to r2 later for unlimited storage.
STORAGE_DRIVER=local
ALLOW_LOCAL_STORAGE_IN_PRODUCTION=true
SIGNED_URL_TTL_SEC=3600
MAX_UPLOAD_MB=2048

# AI keys are added in the website: Admin → AI Models & Keys (Gemini key is enough for Burmese voice).
TTS_PROVIDER=none

WORKER_CONCURRENCY=1
WORKER_CPUS=$(nproc)
WORKER_MEMORY=${WORKER_MEM}
FFMPEG_PRESET=veryfast
FFMPEG_THREADS=0
JOB_TIMEOUT_MIN=60

BACKUP_ENABLED=true
BACKUP_RETENTION_DAYS=14
ENV
  chmod 600 .env
  ok ".env created with random secrets"
  echo "$ADMIN_PASSWORD" > /root/recapai-admin-password.txt && chmod 600 /root/recapai-admin-password.txt
else
  ok ".env exists — keeping it (domain/URLs refreshed)"
  sed -i "s|^DOMAIN=.*|DOMAIN=${DOMAIN}|; s|^WEB_ORIGIN=.*|WEB_ORIGIN=https://${DOMAIN}|; s|^API_PUBLIC_URL=.*|API_PUBLIC_URL=https://${DOMAIN}|" .env
fi

# ---------------------------------------------------------------- 4. origin certificate
say "4/7 Cloudflare Origin Certificate"
mkdir -p deploy/certs
if [ ! -s deploy/certs/origin.pem ] || [ ! -s deploy/certs/origin.key ]; then
  die "Missing deploy/certs/origin.pem and deploy/certs/origin.key.
     Create them in Cloudflare → SSL/TLS → Origin Server → Create Certificate (see DEPLOY.md, step 3), then re-run.
     From Windows: .\\windows\\deploy-vps.ps1 -CloudflareOnly creates and uploads them automatically."
fi
openssl x509 -in deploy/certs/origin.pem -noout >/dev/null 2>&1 || die "deploy/certs/origin.pem is not a valid certificate"
openssl pkey -in deploy/certs/origin.key -noout >/dev/null 2>&1 || die "deploy/certs/origin.key is not a valid private key"
[ "$(openssl x509 -in deploy/certs/origin.pem -noout -pubkey | openssl sha256)" = "$(openssl pkey -in deploy/certs/origin.key -pubout | openssl sha256)" ] \
  || die "origin.pem and origin.key do not match"
chmod 644 deploy/certs/origin.pem; chmod 640 deploy/certs/origin.key
# Warn (do not fail) when the certificate is for another hostname.
CERT_CN=$(openssl x509 -in deploy/certs/origin.pem -noout -text | grep -A1 "Subject Alternative Name" | tail -1 | tr ',' '\n' | grep -o 'DNS:[^ ,]*' | head -5 | tr '\n' ' ')
case "$CERT_CN" in
  *"DNS:${DOMAIN}"*|*"DNS:*.${DOMAIN#*.}"*) ok "Certificate covers ${DOMAIN}" ;;
  *) warn "Certificate SANs are: ${CERT_CN:-unknown} — Cloudflare may show error 526 until it covers ${DOMAIN}" ;;
esac
ok "Origin certificate valid until $(openssl x509 -in deploy/certs/origin.pem -noout -enddate | cut -d= -f2)"

# ---------------------------------------------------------------- 5. build & start
say "5/7 Building & starting containers (first build takes 5–15 minutes)"
$COMPOSE build
$COMPOSE up -d
echo -n "  waiting for the API"
for i in $(seq 1 90); do
  if $COMPOSE exec -T api node -e "fetch('http://127.0.0.1:4000/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1; then
    echo; ok "API healthy"; break
  fi
  echo -n "."; sleep 5
  if [ "$i" = 90 ]; then
    echo; $COMPOSE logs --tail=100 api; die "API did not become healthy"
  fi
done

echo -n "  waiting for the web app"
for i in $(seq 1 60); do
  if $COMPOSE exec -T web node -e "fetch('http://127.0.0.1:3000/').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1; then
    echo; ok "Web healthy"; break
  fi
  echo -n "."; sleep 5
  if [ "$i" = 60 ]; then echo; warn "Web did not answer yet (it may still be compiling) — check: $COMPOSE logs web"; fi
done

$COMPOSE ps

# ---------------------------------------------------------------- 6. public check
say "6/7 Public check https://${DOMAIN}/api/health"
PUB=""
for i in $(seq 1 12); do
  PUB=$(curl -fsS -m 10 -o /dev/null -w '%{http_code}' "https://${DOMAIN}/api/health" 2>/dev/null || true)
  [ "$PUB" = "200" ] && break
  sleep 5
done
if [ "$PUB" = "200" ]; then
  ok "https://${DOMAIN} answers from the internet"
else
  warn "Public check returned '${PUB:-no answer}'. Common causes:"
  warn "  521/522 → ports 80/443 closed in the PROVIDER firewall"
  warn "  525/526 → Cloudflare SSL mode is not Full (strict), or the origin certificate is for another hostname"
  warn "  DNS     → the Cloudflare A record does not point at this server yet (wait 1–2 minutes)"
fi

# ---------------------------------------------------------------- 7. backups
say "7/7 Daily database backup to /var/backups/recapai"
mkdir -p /var/backups/recapai
cat > /etc/cron.d/recapai-backup <<CRON
# RecapAI: nightly pg_dump (keeps 14 days)
30 3 * * * root cd ${APP_DIR} && ${COMPOSE} exec -T postgres sh -c 'pg_dump -U \$POSTGRES_USER \$POSTGRES_DB' | gzip -9 > /var/backups/recapai/recap-\$(date +\%F).sql.gz && find /var/backups/recapai -name '*.sql.gz' -mtime +14 -delete
CRON
chmod 644 /etc/cron.d/recapai-backup
ok "Cron installed (/etc/cron.d/recapai-backup)"

echo
printf '\033[1;32m🎉 RecapAI is running at https://%s\033[0m\n' "$DOMAIN"
if [ -f /root/recapai-admin-password.txt ]; then
  echo "   Admin login : ${ADMIN_EMAIL}"
  echo "   Password    : $(cat /root/recapai-admin-password.txt)   (also saved in /root/recapai-admin-password.txt — change it after login)"
fi
echo "   Next: log in → Admin → AI Models & Keys → Add provider key (Google Gemini) → Recommended"
echo "   Health report any time:  bash deploy/doctor.sh"
