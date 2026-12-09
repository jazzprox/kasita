# Kasita atlas — 02 Data model & the ledger

Households are the tenancy: a `User` joins a `Household` by `Invite` (no public
sign-up; the first account comes from `python -m app.cli create-admin`).
`Membership.role` is `owner`/`member`; `ApiKey` rows are per agent, optionally
read-only, scoped to the household.

## The interesting tables
| Table | Purpose |
|---|---|
| `products` / `product_barcodes` | the household's known goods; barcodes may point at the same product |
| `stock_entries` | physical quantities per **location** (pantry, freezer…) with `best_before`, `frozen_at` |
| `stock_events` | **append-only ledger**: `purchase / consume / open / spoil / adjust`; powers undo, waste, spending, nutrition |
| `shopping_items` (+ `shopping_ticks`) | the open list and its history |
| `receipts` → `receipt_lines` (→ `receipt_alias`, `receipt_department`) | scanned receipts, confirmed after matching; `spending_only` lines book money with no stock |
| `stores` + `geocode_cache` | stores with addresses on the map; `market_prices` / `market_price_changes` | online price tracking per store |
| `recipes` → `recipe_ingredients`, `meal_plans` | cooking; the cook screen checks the pantry |
| `bills` | household bills, not groceries |
| `integrations` | Securo (card-payment matching) and friends |

## Facts the engine keeps true
- Spending = `stock_events(kind=purchase)` **plus** confirmed `spending_only`
  receipt lines — money without stock is still money.
- Waste = `stock_events(kind=spoil)`: quantity × last unit price. Surfaces in the
  MCP `waste` tool and the weekly digest.
- Frozen food ignores printed best-before dates (the expiry digest skips frozen;
  a separate 60-day "use these up" nudge covers the freezer).
