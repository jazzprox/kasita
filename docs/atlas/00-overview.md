# Kasita atlas — 00 Overview

**What it is:** a self-hosted household pantry. Shopping list, stock with
best-before dates, barcode and receipt scanning, recipes and cooking, price
tracking per store, bills — shared per household, no public cloud account.

**Thesis:** a home should run on infrastructure the family owns. The app has no
credit economy (that is the point — see OOC's reviews), no cloud sync to someone
else's box, and the data sits in a bind mount on our own disk, backed up daily.

**Served as:**
- `kasita.jazzproxy.com` — the Flutter **web** build (CI-built, see 03-deploy)
- Android app — signed CI release
- `kasita.jazzproxy.com/mcp` — an **MCP server** so agents (Claude, Hermes,
  OpenClaw…) can drive the pantry; keys are minted in the app's **Agents screen**

**Deliberate omissions** (do not "helpfully" add these back):
- **No billing / no credits** — BYO-key for agents, free for the household
- **No cloud sync / no accounts on someone else's server**
- **No local AI inference** — the LLM screens call the configured provider
- **Kroger barcode lookups stay credential-gated** (US-only data, household
  is not in the US) — the cascade works fully without it

**Where to look:** 01-architecture-deploy · 02-data-model-mcp · the research
docs beside them. Screens live in `app/lib/screens/`, one per verb of the app.
