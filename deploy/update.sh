#!/usr/bin/env bash
# Update RecapAI to the latest code with zero data loss.
#   cd /opt/recapai && sudo bash deploy/update.sh
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE="docker compose -f docker-compose.yml -f deploy/docker-compose.cloudflare.yml"

say()  { printf '\n\033[1;35m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  ✔ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m  ✘ %s\033[0m\n' "$*"; exit 1; }

say "1/5 Backing up the database"
mkdir -p /var/backups/recapai
if $COMPOSE ps --status running --services 2>/dev/null | grep -qx postgres; then
  $COMPOSE exec -T postgres sh -c 'pg_dump -U $POSTGRES_USER $POSTGRES_DB' | gzip -9 > "/var/backups/recapai/pre-update-$(date +%F-%H%M).sql.gz"
  ok "Backup: /var/backups/recapai/pre-update-$(date +%F-%H%M).sql.gz"
  # keep the last 10 pre-update dumps
  ls -1t /var/backups/recapai/pre-update-*.sql.gz 2>/dev/null | tail -n +11 | xargs -r rm -f
else
  warn "postgres is not running — skipping the backup (first install?)"
fi

say "2/5 Pulling the latest code"
if [ -d .git ]; then
  BRANCH="${DEPLOY_BRANCH:-main}"
  BEFORE=$(git rev-parse --short HEAD)
  git fetch --prune origin "$BRANCH" && git reset --hard "origin/$BRANCH"
  AFTER=$(git rev-parse --short HEAD)
  if [ "$BEFORE" = "$AFTER" ]; then ok "Already at $AFTER"; else ok "$BEFORE -> $AFTER"; fi
  git --no-pager log --oneline -3
else
  warn "Not a git checkout — using the files already on disk"
fi

say "3/5 Rebuilding images (unchanged layers are cached)"
$COMPOSE build
ok "Images built"

say "4/5 Restarting (migrations run automatically in the API container)"
$COMPOSE up -d
echo -n "  waiting for the API"
for i in $(seq 1 90); do
  if $COMPOSE exec -T api node -e "fetch('http://127.0.0.1:4000/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1; then
    echo; ok "API healthy"; break
  fi
  echo -n "."; sleep 5
  if [ "$i" = 90 ]; then echo; $COMPOSE logs --tail=100 api; die "API did not become healthy after an update"; fi
done

# Free space from superseded build layers
docker image prune -f >/dev/null 2>&1 || true

say "5/5 Status"
$COMPOSE ps
DOMAIN=$(grep -m1 '^DOMAIN=' .env | cut -d= -f2-)
if [ -n "${DOMAIN:-}" ]; then
  CODE=$(curl -fsS -m 15 -o /dev/null -w '%{http_code}' "https://${DOMAIN}/api/health" 2>/dev/null || echo 000)
  [ "$CODE" = "200" ] && ok "Public health: https://${DOMAIN} -> 200" || warn "Public check -> ${CODE} (Cloudflare may need a minute)"
fi
printf '\033[1;32m✔ Updated\033[0m\n'
