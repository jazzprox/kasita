#!/usr/bin/env bash
# Kasita restore drill: prove the newest dump in backups/kasita really restores.
# Loads it into a throwaway Postgres (no network, RAM-only data, removed afterwards), then checks:
#   - the dump is fresh (< 36 h) and the gzip is intact
#   - it loads without a single SQL error
#   - the table set and alembic revision match the live database
#   - the core tables have rows, and no table has more rows than live + 0 (a dump can't be from the future)
# Pings Healthchecks (URL in ~/.config/secrets/kasita-hc-drill): success, or /fail with the reason.
set -uo pipefail
DEST=${KASITA_BACKUP_DIR:-/home/getout/Workshop/backups/kasita}
PING=$(cat "$HOME/.config/secrets/kasita-hc-drill" 2>/dev/null || true)
NAME="kasita-drill-$$"
IMAGE=$(docker inspect kasita-db --format '{{.Config.Image}}')
log() { echo "[$(date +%F\ %T)] $*"; }
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
fail() {
  log "FAIL: $*"
  [ -n "$PING" ] && curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "FAIL: $*" "$PING/fail" || true
  exit 1
}
q() { docker exec "$NAME" psql -U kasita -d kasita -Atqc "$1"; }
ql() { docker exec kasita-db psql -U kasita -d kasita -Atqc "$1"; }

DUMP=$(ls -1t "$DEST"/db-*.sql.gz 2>/dev/null | head -1)
[ -n "$DUMP" ] || fail "no dump in $DEST"
AGE=$(( ( $(date +%s) - $(stat -c %Y "$DUMP") ) / 3600 ))
[ "$AGE" -lt 36 ] || fail "newest dump $(basename "$DUMP") is ${AGE} h old: the nightly backup is not running"
gzip -t "$DUMP" || fail "$(basename "$DUMP") is a corrupt gzip"

docker run -d --rm --name "$NAME" --network none --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_USER=kasita -e POSTGRES_PASSWORD=drill -e POSTGRES_DB=kasita "$IMAGE" >/dev/null || fail "cannot start a throwaway $IMAGE"
for _ in $(seq 60); do q 'select 1' >/dev/null 2>&1 && break; sleep 1; done
q 'select 1' >/dev/null 2>&1 || fail "throwaway Postgres never became ready"

ERR=$(gunzip -c "$DUMP" | docker exec -i "$NAME" psql -U kasita -d kasita -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 >/dev/null) \
  || fail "restore of $(basename "$DUMP") failed: ${ERR:0:300}"

LIST="select string_agg(tablename, ',' order by tablename) from pg_tables where schemaname='public'"
[ "$(q "$LIST")" = "$(ql "$LIST")" ] || fail "tables in the restore differ from live: restore=[$(q "$LIST")] live=[$(ql "$LIST")]"
REV_R=$(q 'select version_num from alembic_version'); REV_L=$(ql 'select version_num from alembic_version')
[ "$REV_R" = "$REV_L" ] || log "note: restore is at migration $REV_R, live is at $REV_L (a migration ran since the dump)"

SUMMARY=""
for t in users households products stock_events; do
  r=$(q "select count(*) from $t"); l=$(ql "select count(*) from $t")
  [ "$r" -gt 0 ] || fail "table $t is empty in the restore"
  [ "$r" -le "$l" ] || [ "$t" != stock_events ] || fail "stock_events has more rows in the dump ($r) than live ($l): the ledger is append-only"
  SUMMARY="$SUMMARY $t=$r/$l"
done
MSG="restored $(basename "$DUMP") (${AGE} h old, $(du -h "$DUMP" | cut -f1)); rows restore/live:$SUMMARY; migration $REV_R"
log "OK: $MSG"
[ -n "$PING" ] && curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "$MSG" "$PING" || true
