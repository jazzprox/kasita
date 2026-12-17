#!/usr/bin/env bash
# Ship the server to kasita-vps (RackNerd Chicago, since 2026-12-17): copy the working tree, rebuild, health-check.
# Code and data live in /opt/kasita on the VPS; data/ and backups/ there are never touched by this script.
# SSH alias `kasita-vps` (~/.ssh/config, key ~/.ssh/kasita_vps, user ops).
set -euo pipefail
cd "$(dirname "$0")/.."
rsync -az --delete \
  --exclude /data/ --exclude /backups/ --exclude .git/ --exclude /app/ \
  --exclude 'server/build/' --exclude '__pycache__/' --exclude '*.egg-info/' \
  ./ kasita-vps:/opt/kasita/
ssh kasita-vps 'cd /opt/kasita && chmod 600 .env && docker compose up -d --build kasita 2>&1 | tail -2
for i in $(seq 30); do curl -fsS -m 5 127.0.0.1:3008/api/health >/dev/null 2>&1 && break; sleep 2; done
curl -fsS -m 5 127.0.0.1:3008/api/health && echo'
echo "deployed $(git rev-parse --short HEAD)$(git diff --quiet || echo ' + uncommitted changes') to kasita-vps"
