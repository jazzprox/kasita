# Kasita — Working Rules

Self-hosted household pantry ERP: shopping, stock with best-before dates, barcode
and receipt scanning, recipes, price tracking, bills, and an agent-facing **MCP
server**. FastAPI + Postgres server, Flutter app (Android + web), no public cloud
dependencies beyond the free barcode lookups.

---

## RULE 0 — Read the atlas first

Before touching code, read `docs/atlas/`. It is short on purpose, and it records
several **deliberate omissions** (no billing, no cloud sync, no Kroger without
credentials, no local AI) that look like gaps if you arrive cold.

## RULE 1 — Versions are looked up, never inherited

Never pin a version from memory or from a neighbouring container on this box.
Docker Hub tags, `pip index versions`, Flutter/Dart release feeds — state the
version and the date checked.

## RULE 2 — Barcode lookups have real quotas

Lookups cascade: own products → Open Food/Products/Beauty Facts → UPCitemdb
(free tier: **100/day**, cached **30 days**) → Kroger **only if credentials are
configured** (US-only grocery data; the household is not in the US). Never bypass
the cache and never add another paid-tier provider without reading its quota page.

## RULE 3 — Deploy chains are the only ways to ship

- **Server**: runs on **kasita-vps** (RackNerd Chicago, 2 GB, since 2026-12-17), not on
  the home box. Ship with `scripts/deploy-vps.sh` (rsync to `/opt/kasita` + `docker compose
  up -d --build kasita` there + health check). Dockerfile bakes `app/`, `migrations/`, `web/`.
  SSH: `ssh kasita-vps` (user ops, key `~/.ssh/kasita_vps`, ufw rate-limits SSH: reuse the
  connection). Cloudflare Tunnel `kasita-vps` runs from `/opt/cloudflared` on the VPS; no ports open.
  The home copy (`docker ps -a | grep kasita`) is stopped and is NOT live.
- **Web app**: built by GitHub Actions (dart2js needs >1.5 GB RAM the box does not
  reliably have), published to the `web-dist` branch on push to `main`
  (`paths: app/**`). Then `scripts/deploy-web.sh` pulls it and rebuilds the
  container. Never run `flutter build web` on the home server.
- **Android**: CI builds and releases the signed APK (`KEYSTORE_BASE64`,
  `KEYSTORE_PASSWORD` secrets); skipped until secrets exist.

## RULE 4 — Backups are installed, don't duplicate them

On kasita-vps, `ops` crontab: `scripts/backup-db.sh` (keep 14) daily **03:33** →
`/opt/kasita/backups/`, `restore-drill.sh` Sun 04:30, and the 7 digest/market jobs (were
systemd user timers at home, now disabled). Off-site: the home box PULLS the dump + photos
over SSH in `~/.local/bin/backup-prepare.sh` (02:50) and Backrest ships them to R2 — the VPS
holds no backup credentials. If you change the schema, take a manual dump **before** the migration.

## RULE 5 — MCP keys are per agent

`server/app/routers/mcp.py` implements JSON-RPC over HTTP with a fixed tool set
(pantry, expiring, shopping_list, product, spending, nutrition, recipes,
add_to_shopping_list, tick_off, used, waste). Keys are **per agent** with
read-only scoping; write tools are gated by `ApiKey`. Changes to the tool set
must come with a test and keep read-only keys read-only.

## RULE 6 — CRUD mandate

Every entity gets full CRUD with tests, in the existing routers' style. A
read-only endpoint for something the UI can create is a bug.

## RULE 7 — The stock event log is the ledger

`stock_events` (purchase/consume/open/spoil/*adjust*) is append-only and powers
undo, waste, spending and nutrition. Never mutate it; new features read it.

## RULE 8 — Secrets live in `.env` + `docker-compose.yml` for the container, and
`~/.config/secrets/` for deploy keys. Never commit them.

## RULE 9 — The database is a bind mount (`/opt/kasita/data/postgres` on kasita-vps)

Rebuilding the container preserves data; deleting the *directory* does not.
The collation is refreshed (17.11-alpine/musl matches its cluster).

## RULE 10 — UI text goes through `lib/i18n.dart`

Screens use `tr()`; a bare English literal in a widget is a bug.
