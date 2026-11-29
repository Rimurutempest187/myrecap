#!/usr/bin/env bash
# RecapAI — health report for this VPS. Run on the server:
#   bash deploy/doctor.sh
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE="docker compose -f docker-compose.yml -f deploy/docker-compose.cloudflare.yml"
DOMAIN=$(grep -m1 '^DOMAIN=' .env 2>/dev/null | cut -d= -f2-)
DOMAIN=${DOMAIN:-unknown}

b() { printf '\n\033[1;35m==> %s\033[0m\n' "$*"; }
g() { printf '\033[1;32m  ✔ %s\033[0m\n' "$*"; }
y() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }

b "1. System"
. /etc/os-release 2>/dev/null && echo "  OS      : ${PRETTY_NAME:-unknown}"
echo "  CPU     : $(nproc) vCPU"
awk '/MemTotal/ {printf "  RAM     : %.1f GB\n", $2/1024/1024}' /proc/meminfo
awk '/SwapTotal/ {printf "  Swap    : %.1f GB\n", $2/1024/1024}' /proc/meminfo
df -h / | awk 'NR==2 {printf "  Disk /  : %s of %s used (%s)\n", $3, $2, $5}'
free -m | awk 'NR==2 {printf "  Mem use : %s MB used / %s MB total\n", $3, $2}'
echo "  Load    : $(cut -d' ' -f1-3 /proc/loadavg)"
echo "  Uptime  : $(uptime -p 2>/dev/null || uptime)"

b "2. Docker"
docker --version 2>/dev/null || y "Docker is not installed"
docker compose version 2>/dev/null || y "compose plugin is missing"
docker info --format '  Containers: {{.Containers}} running / {{.ContainersStopped}} stopped | Images: {{.Images}}' 2>/dev/null || y "Docker daemon is not running"

b "3. Containers"
$COMPOSE ps 2>/dev/null || y "not installed here"

b "4. Health"
# Caddy refuses non-Cloudflare traffic except 127.0.0.1 (ORIGIN_ALLOW_EXTRA), so ask through TLS locally.
LOCAL=$(curl -fsSk -m 10 --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/api/health" 2>/dev/null || true)
[ -n "$LOCAL" ] && g "Local  : $LOCAL" || y "Local  : no answer from Caddy on 127.0.0.1 (is caddy running?)"
PUB=$(curl -fsS -m 15 "https://${DOMAIN}/api/health" 2>/dev/null || true)
[ -n "$PUB" ] && g "Public : $PUB" || y "Public : https://${DOMAIN}/api/health did not answer"

b "5. Gemini reachability (must work for Burmese voice + script)"
CODE=$(curl -s -o /dev/null -m 20 -w '%{http_code}' https://generativelanguage.googleapis.com/v1beta/models 2>/dev/null || echo 000)
T=$(curl -s -o /dev/null -m 20 -w '%{time_total}' https://generativelanguage.googleapis.com/v1beta/models 2>/dev/null || echo 0)
case "$CODE" in
  000) y "Cannot reach generativelanguage.googleapis.com — DNS/egress problem" ;;
  400|401|403) g "Reachable (HTTP $CODE in ${T}s — 400/401/403 just means no API key in this probe)" ;;
  *) g "Reachable (HTTP $CODE in ${T}s)" ;;
esac

b "6. TLS on the origin"
CN=$(echo | openssl s_client -connect 127.0.0.1:443 -servername "$DOMAIN" 2>/dev/null | openssl x509 -noout -subject -enddate 2>/dev/null || true)
if [ -n "$CN" ]; then g "$(echo "$CN" | tr '\n' ' ')"; else y "Port 443 did not present a certificate"; fi

b "7. Disk by Docker object"
docker system df 2>/dev/null || true

b "8. Recent errors (last 200 lines per service)"
for s in api worker web caddy; do
  ERRS=$($COMPOSE logs --tail=200 "$s" 2>/dev/null | grep -iE 'error|fatal|ECONNREFUSED|OutOfMemory|unhandled' | tail -5)
  if [ -n "$ERRS" ]; then y "$s:"; echo "$ERRS" | sed 's/^/      /'; fi
done
echo

b "9. Recent backups"
ls -lht /var/backups/recapai 2>/dev/null | head -5 || y "No backups yet"

echo
echo "  If something is wrong:   $COMPOSE logs -f --tail=120 api worker"
echo "  Restart:                 cd $(pwd) && $COMPOSE up -d --force-recreate api worker web caddy"
