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
| Server code | commit → `scripts/deploy-vps.sh` (kasita-vps, since 2026-12-17) |
| Web app | push to `main` (paths `app/**`) → GitHub Actions builds → `web-dist` branch → `scripts/deploy-web.sh` → container rebuild |
| Android | push to `main` → CI builds signed APK, publishes a GitHub release (skipped unless secrets exist) |
| DB backups | on kasita-vps: `scripts/backup-db.sh` cron **03:33**, keep 14; home pulls a copy nightly → R2 |

## MCP (agents)
`server/app/routers/mcp.py`: JSON-RPC over HTTP at `/mcp`, auth by per-agent API
key (`x-api-key` or Bearer), household-scoped, **read-only keys see only the read
tools**. The Agents screen in the app mints keys and prints a ready
`claude mcp add` command. Tool set: pantry, expiring, shopping_list, product,
spending, nutrition, recipes, add_to_shopping_list, tick_off, used, waste.

## Hosting (since 2026-12-17)
Kasita runs on **kasita-vps**: RackNerd KVM, Chicago, 2 GB / 2 vCPU / 35 GB, Ubuntu 26.04,
`192.3.112.210`, ~80 ms from Curaçao. Moved off the home box so the world-reachable API isn't next to
the household's other services, and for uptime (home box: bad RAM, power/ISP cuts).
- **Ingress**: Cloudflare Tunnel `kasita-vps` (container in `/opt/cloudflared`, ingress managed in the
  Cloudflare API) → `http://kasita:8000`. ufw allows only SSH (rate-limited); no HTTP ports open.
  The country rule still blocks the web UI and `/mcp` outside CW/VE; `/api/` is open for the Play app.
- **Client IP**: `throttle.client_ip` trusts `CF-Connecting-IP` (set by Cloudflare, unforgeable via the
  tunnel); there is no nginx in front any more.
- **Home services** (ntfy, GlitchTip, Securo, Healthchecks) are reached over their public hostnames;
  the VPS IP is on the allowlist (Cloudflare geo rule + nginx `own-ips-sync` STATIC + CrowdSec).
- **Sign-in rate limit** (Cloudflare, zone phase `http_ratelimit`; the free plan allows this one rule):
  more than 5 POSTs per 10 s per IP to `/api/auth/login` or `/api/auth/accept-invite` get a 429 for 10 s.
  On top of Kasita's own throttle. CrowdSec's blocklist and scanner bans do **not** cover Kasita since the move.
- **Edge cache**: a Cloudflare Cache Rule keeps the web app's static files (canvaskit, js, assets) at the edge for 1 day; `/`, `/api/`, `/mcp` are never cached. `deploy-web.sh` purges the host after each deploy.
- **Jobs**: the `ops` crontab on the VPS (digests, market refresh, backup, restore drill), TZ America/Curacao.
- **Provider API**: RackNerd's per-VPS API only does boot/reboot/shutdown/status/info
  (`~/.config/secrets/racknerd-api`); no snapshots/reinstall, so the setup is reproducible from this repo.
