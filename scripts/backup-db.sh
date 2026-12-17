#!/usr/bin/env bash
# Kasita DB backup: gzip dump, keep the last 14. Pings Healthchecks (URL in ~/.config/secrets/kasita-hc-backup).
set -euo pipefail
DEST=${KASITA_BACKUP_DIR:-/home/getout/Workshop/backups/kasita}
PING=$(cat "${KASITA_HC_FILE:-$HOME/.config/secrets/kasita-hc-backup}" 2>/dev/null || true)
trap '[ -n "$PING" ] && curl -fsS -m 10 --retry 3 -o /dev/null "$PING/fail" || true' ERR
mkdir -p "$DEST"
STAMP=$(date +%Y%m%d-%H%M)
docker exec kasita-db pg_dump -U kasita -d kasita > "$DEST/db-$STAMP.sql"
gzip -f "$DEST/db-$STAMP.sql"
ls -1t "$DEST"/db-*.sql.gz | tail -n +15 | xargs -r rm --
echo "backed up: db-$STAMP.sql.gz"
[ -z "$PING" ] || curl -fsS -m 10 --retry 3 -o /dev/null "$PING" || true
