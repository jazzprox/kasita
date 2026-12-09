#!/usr/bin/env bash
# Kasita DB backup: gzip dump, keep the last 14.
set -euo pipefail
DEST=/home/getout/Workshop/backups/kasita
mkdir -p "$DEST"
STAMP=$(date +%Y%m%d-%H%M)
docker exec kasita-db pg_dump -U kasita -d kasita > "$DEST/db-$STAMP.sql"
gzip -f "$DEST/db-$STAMP.sql"
ls -1t "$DEST"/db-*.sql.gz | tail -n +15 | xargs -r rm --
echo "backed up: db-$STAMP.sql.gz"
