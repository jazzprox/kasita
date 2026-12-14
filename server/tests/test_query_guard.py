"""Guard against N+1 queries: every household GET endpoint must run the same number of SQL
queries whether the household has a few rows or ten times as many.

The endpoints are discovered from the OpenAPI schema, so a new list endpoint is covered the day it
is added. If one fails, batch the per-row lookups (see products_out in routers/products.py); do not
raise the limit. Endpoints that call out to other services are listed in EXTERNAL with the reason.
"""
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal

import pytest
from sqlalchemy import event

from app.db import SessionLocal, engine
from app.main import app
from app.models import Bill, Receipt, ReceiptLine

EXTERNAL = {
    "/integrations/chatgpt": "talks to OpenAI",
    "/integrations/chatgpt/models": "talks to OpenAI",
    "/integrations/securo": "talks to Securo",
    "/integrations/securo/groceries": "talks to Securo",
    "/bills/securo-accounts": "talks to Securo",
    "/stores/map": "may geocode through OpenStreetMap",
    "/shopping/route": "routes through OpenStreetMap",
}
FEW, MANY = 3, 30


def household_get_paths() -> list[str]:
    prefix = "/api/households/{household_id}"
    return sorted(p[len(prefix):] for p, v in app.openapi()["paths"].items()
                  if p.startswith(prefix) and "get" in v and p.count("{") == 1 and p[len(prefix):] not in EXTERNAL)


def seed(client, h, hid, start, count):
    base = f"/api/households/{hid}"
    today = date.today()
    stores = []
    for i in range(start, start + count):
        stores.append(client.post(f"{base}/stores", json={"name": f"Store {i:03d}"}, headers=h).json()["id"])
        client.post(f"{base}/locations", json={"name": f"Place {i:03d}", "is_freezer": i % 2 == 0}, headers=h)
        client.post(f"{base}/api-keys", json={"name": f"Agent {i:03d}", "read_only": True}, headers=h)
        p = client.post(f"{base}/products", json={"name": f"Item {i:03d}", "barcodes": [f"50000{i:05d}"],
                                                  "category": "Pantry" if i % 2 else "Dairy"}, headers=h).json()["id"]
        client.post(f"{base}/stock/purchase", json={"product_id": p, "quantity": 4, "unit_price": "3.50", "store_id": stores[-1],
                                                    "best_before": str(today + timedelta(days=i % 5))}, headers=h)
        client.post(f"{base}/stock/consume", json={"product_id": p, "quantity": 1}, headers=h)
        client.post(f"{base}/shopping", json={"product_id": p, "quantity": 2}, headers=h)
        client.post(f"{base}/shopping", json={"name": f"Loose thing {i:03d}"}, headers=h)
        r = client.post(f"{base}/recipes", json={"title": f"Recipe {i:03d}", "uses": [f"Item {i:03d}"], "missing": ["lime"]},
                        headers=h).json()
        client.put(f"{base}/plan/{(today + timedelta(days=i)).isoformat()}", json={"recipe_id": r["id"]}, headers=h)
        with SessionLocal() as db:
            rc = Receipt(household_id=hid, store_id=stores[-1], store_name=f"Store {i:03d}", status="confirmed",
                         purchased_on=today - timedelta(days=i), total=Decimal("12.00"), currency="XCG",
                         created_at=datetime.now(timezone.utc), confirmed_at=datetime.now(timezone.utc))
            db.add(rc)
            db.flush()
            for pos in range(3):
                db.add(ReceiptLine(receipt_id=rc.id, position=pos, raw_text=f"RAW {i} {pos}", name=f"Item {i:03d}",
                                   quantity=Decimal(1), unit_price=Decimal("4.00"), line_total=Decimal("4.00"), product_id=p))
            db.add(Bill(household_id=hid, status="read", biller="Aqualectra", total=Decimal("50.00"), currency="XCG",
                        due_date=today + timedelta(days=i), lines=[{"service": "water", "amount": "50.00"}]))
            db.commit()


def count_queries(client, path, h):
    n = [0]

    def hook(*_a, **_k):
        n[0] += 1
    event.listen(engine, "before_cursor_execute", hook)
    try:
        r = client.get(path, headers=h)
    finally:
        event.remove(engine, "before_cursor_execute", hook)
    return r, n[0]


def test_discovery_finds_the_list_endpoints():
    paths = household_get_paths()
    assert len(paths) >= 20 and {"/products", "/stock", "/shopping", "/receipts", "/recipes", "/stores", "/bills"} <= set(paths)


def test_no_endpoint_adds_queries_per_row(client, jazz):
    h, hid = jazz
    base = f"/api/households/{hid}"
    seed(client, h, hid, 0, FEW)
    few = {p: count_queries(client, base + p, h) for p in household_get_paths()}
    seed(client, h, hid, FEW, MANY - FEW)
    many = {p: count_queries(client, base + p, h) for p in household_get_paths()}
    bad_status = {p: r.status_code for p, (r, _) in many.items() if r.status_code != 200}
    assert not bad_status, f"endpoints that did not answer 200 with seeded data: {bad_status}"
    growth = {p: (few[p][1], many[p][1]) for p in many if many[p][1] > few[p][1]}
    assert not growth, (f"queries grow with the number of rows (few -> many, {FEW} -> {MANY} of everything): {growth}. "
                        "Batch the per-row lookups instead of raising a limit.")
