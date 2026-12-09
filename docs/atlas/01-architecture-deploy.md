# Kasita atlas — 01 Architecture & deploy

```
Flutter app (lib/)                FastAPI server (server/app/)         Postgres 17
  api.dart → /api/…  ──HTTPS──►    routers/ (admin, auth, bills, households,
  MMKV-free; offline cache          integrations, mcp, products, receipts,
  in app state only                 recipes, shopping, stock, stores)
  home widget sync ◄────────────    services/ (barcodes, digest, market,
                                    prices, receipts, receipt_scan, securo,
                                    chatgpt, codex, nutrition, mealplan, …)
kasita-db (postgres:17.11-alpine)  ◄── bind mount data/postgres
```

## Server
- Routers are thin; the work is in `services/`. The **stock event log**
  (`stock_events`, append-only) is the ledger — purchases, consumption, spoilage,
  adjustments — and powers undo, waste, spending, nutrition.
- 21 test files (`server/tests/`), currently **156 passed** via
  `python:3.12-slim` + `pip install ".[test]"` + `pytest -q` (the host has no
  pytest; run tests in a disposable container).

## Deploy chains (the only ways to ship)
| What | How |
|---|---|
| Server code | commit → `docker compose up -d --build kasita` |
| Web app | push to `main` (paths `app/**`) → GitHub Actions builds → `web-dist` branch → `scripts/deploy-web.sh` → container rebuild |
| Android | push to `main` → CI builds signed APK, publishes a GitHub release (skipped unless secrets exist) |
| DB backups | `scripts/backup-db.sh`, cron **03:33** daily, keep 14 |

## MCP (agents)
`server/app/routers/mcp.py`: JSON-RPC over HTTP at `/mcp`, auth by per-agent API
key (`x-api-key` or Bearer), household-scoped, **read-only keys see only the read
tools**. The Agents screen in the app mints keys and prints a ready
`claude mcp add` command. Tool set: pantry, expiring, shopping_list, product,
spending, nutrition, recipes, add_to_shopping_list, tick_off, used, waste.
