#!/usr/bin/env bash
# Kasita restore drill: prove the newest dump in backups/kasita really restores.
# Loads it into a throwaway Postgres (no network, RAM-only data, removed afterwards), then checks:
#   - the dump is fresh (< 36 h) and the gzip is intact
#   - it loads without a single SQL error
#   - the table set and alembic revision match the live database
#   - the core tables have rows, and the stock ledger is identical to live (append-only: nothing changed, nothing lost)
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
# The ledger is append-only (rule 7): every event in the restore must exist in live, identical, and no event that
# was already in live when the dump was taken may be missing from the restore.
# user_id is compared apart: deleting an account blanks it in live (the only allowed change to the log).
LEDGER_COLS="id, md5(concat_ws('|', household_id, product_id, entry_id, kind, quantity, unit_price, store_id, at)), coalesce(user_id, '')"
LIVE_IDS=$(mktemp); trap 'cleanup; rm -f "$LIVE_IDS"' EXIT
docker exec kasita-db psql -U kasita -d kasita -Atc "copy (select $LEDGER_COLS, extract(epoch from at) from stock_events) to stdout" > "$LIVE_IDS"
DUMP_EPOCH=$(stat -c %Y "$DUMP")
CHECK=$({
  echo "create temp table live_ledger(id text, h text, uid text, ep numeric);"
  echo "copy live_ledger from stdin;"
  cat "$LIVE_IDS"
  echo '\.'
  echo "create temp table live_households(id text);"
  echo "copy live_households from stdin;"
  ql "select id from households"
  echo '\.'
  echo "select (select count(*) from stock_events s left join live_ledger l on l.id = s.id where l.id is null and exists (select 1 from live_households lh where lh.id = s.household_id) or l.h <> md5(concat_ws('|', s.household_id, s.product_id, s.entry_id, s.kind, s.quantity, s.unit_price, s.store_id, s.at)) or (l.uid <> '' and l.uid <> coalesce(s.user_id, ''))) || ' ' || (select count(*) from live_ledger l where l.ep < $DUMP_EPOCH - 300 and not exists (select 1 from stock_events s where s.id = l.id));"
} | docker exec -i "$NAME" psql -U kasita -d kasita -v ON_ERROR_STOP=1 -Atq 2>&1) || fail "ledger comparison could not run: ${CHECK:0:200}"
read -r CHANGED LOST <<< "$CHECK"
[ "$CHANGED" = 0 ] || fail "$CHANGED stock events in the restore differ from live or are unknown to live: the ledger must be append-only"
[ "$LOST" = 0 ] || fail "$LOST stock events that existed when the dump was taken are missing from the restore"
NEWEST=$(q "select coalesce(to_char(max(at),'YYYY-MM-DD HH24:MI'),'-') from stock_events")
MSG="restored $(basename "$DUMP") (${AGE} h old, $(du -h "$DUMP" | cut -f1)); rows restore/live:$SUMMARY; ledger identical to live (newest event $NEWEST); migration $REV_R"
log "OK: $MSG"
[ -n "$PING" ] && curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "$MSG" "$PING" || true
