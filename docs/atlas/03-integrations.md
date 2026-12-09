# Kasita — Integration audit notes

**Kroger** (`services/barcodes.py`, `tests/test_kroger.py`): the 4th barcode
lookup provider, behind `settings.kroger_client_id/secret`. It is **opt-in** —
with empty credentials the cascade is: household's own products → Open Food /
Products / Beauty Facts → UPCitemdb (free: 100/day, 30-day cache). The household
is not in the US, so leave it credential-less unless a US store matters someday;
removing it would break the test file for no gain. **Verdict: keep as dormant
opt-in, documented in Rule 2.**

**Securo** (finance app of the household): receipts match card payments —
Securo status/connect endpoints, a Securo screen and a monthly Securo digest
(1st of each month: last month's grocery payments next to Kasita's receipts).

**Mystery resolved — the Agents screen**: `app/lib/screens/agents.dart` is the
**MCP key manager**: one API key per agent (OpenClaw, Hermes, Claude…), the
server URL, and a ready-made `claude mcp add` command to copy. It reads
`apiKeys(hid)` and hides the Home-screen widget's key. No backend agent router
is missing — the screen *is* the backend's key UI.

**Digests** (ntfy push, systemd **user** timers on the host):
| Timer | Kind | When |
|---|---|---|
| kasita-expiry | use these soon | morning, only when something expires today/tomorrow |
| kasita-budget | 80% / 100% alerts | daily check |
| kasita-market-digest | online prices | via `market.digest` |
| kasita-securo-month | last month's groceries | 1st of month |
| kasita-freezer | freezer check | 1st of month |
| kasita-weekly | groceries this week + price changes + **waste this month** | Sunday 18:00 |

**Waste (added 2026-12-09):** `digest.waste()` — `stock_events(kind=spoil)` over
N days, quantity × unit price, top offenders first. Folded into the weekly
digest and exposed as the MCP `waste` tool. 156 server tests still green.
