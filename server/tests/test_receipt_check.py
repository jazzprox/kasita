from datetime import datetime, timedelta, timezone
from decimal import Decimal

from app.db import SessionLocal
from app.models import MarketPrice, MarketPriceChange, Product, Store, StockEvent
from tests.test_round_j import _p


def seed(client, h, hid):
    """A product at Mangusa with a price history: 10.00 until 10 days ago, 12.00 since."""
    p = _p(client, h, hid, name="Colgate toothpaste", barcodes=["035000463838"])
    now = datetime.now(timezone.utc)
    with SessionLocal() as db:
        db.add(MarketPrice(retailer="mangusa", sku="0003500046383", name="Colgate", price=Decimal("12.00"),
                           regular_price=Decimal("12.00"), fetched_at=now, first_seen=now - timedelta(days=30)))
        db.add(MarketPriceChange(retailer="mangusa", sku="0003500046383", price=Decimal("10.00"), at=now - timedelta(days=30)))
        db.add(MarketPriceChange(retailer="mangusa", sku="0003500046383", price=Decimal("12.00"), at=now - timedelta(days=10)))
        mang = Store(household_id=hid, name="Mangusa Hypermarket B.V.")
        goisco = Store(household_id=hid, name="Goisco")
        db.add_all([mang, goisco])
        db.flush()
        ids = (mang.id, goisco.id)
        db.commit()
    return p["id"], ids, now


def buy(pid, hid, store_id, when, price):
    with SessionLocal() as db:
        db.add(StockEvent(household_id=hid, product_id=pid, kind="purchase", quantity=Decimal(1),
                          unit_price=Decimal(price), store_id=store_id, at=when))
        db.commit()


def test_receipt_check_compares_with_the_price_that_day(client, jazz):
    h, hid = jazz
    pid, (mang, goisco), now = seed(client, h, hid)
    buy(pid, hid, mang, now - timedelta(days=20), "10.00")   # same as the 10.00 of that day
    buy(pid, hid, mang, now - timedelta(days=15), "11.00")   # 1.00 more than that day's 10.00 (today's 12.00 would hide it)
    buy(pid, hid, mang, now - timedelta(days=2), "12.02")    # within tolerance of 12.00
    buy(pid, hid, goisco, now - timedelta(days=3), "9.00")   # another shop: not compared
    r = client.get(f"/api/households/{hid}/shopping/market/receipt-check", headers=h)
    assert r.status_code == 200, r.text
    out = r.json()
    rows = sorted(out["rows"], key=lambda x: x["date"])
    assert [(Decimal(str(x["paid"])), Decimal(str(x["online"])), x["status"], x["basis"]) for x in rows] == [
        (Decimal("10.00"), Decimal("10.00"), "same", "that day"), (Decimal("11.00"), Decimal("10.00"), "paid_more", "that day"),
        (Decimal("12.02"), Decimal("12.00"), "same", "that day")]
    assert out["summary"] == {"compared": 3, "same": 2, "differ": 1, "proven_compared": 3, "proven_differ": 1}
    assert client.get(f"/api/households/{hid}/shopping/market/receipt-check?days=5", headers=h).json()["summary"]["compared"] == 1


def test_purchase_before_the_price_history_is_labelled_current(client, jazz):
    h, hid = jazz
    pid, (mang, _), now = seed(client, h, hid)
    buy(pid, hid, mang, now - timedelta(days=60), "9.00")
    row = client.get(f"/api/households/{hid}/shopping/market/receipt-check", headers=h).json()["rows"][0]
    assert row["basis"] == "current" and Decimal(str(row["online"])) == Decimal("12.00") and row["status"] == "paid_less"
    s = client.get(f"/api/households/{hid}/shopping/market/receipt-check", headers=h).json()["summary"]
    assert s["proven_compared"] == 0 and s["proven_differ"] == 0   # not proof, today's price is not that day's


def test_case_price_offers_and_unlisted_products_are_skipped(client, jazz):
    h, hid = jazz
    pid, (mang, _), now = seed(client, h, hid)
    with SessionLocal() as db:
        db.query(MarketPrice).update({"pack_note": "case of 12: 30.00"})
        db.commit()
    buy(pid, hid, mang, now, "2.50")
    other = _p(client, h, hid, name="Unlisted", barcodes=["5449000000996"])["id"]
    buy(other, hid, mang, now, "3.00")
    assert client.get(f"/api/households/{hid}/shopping/market/receipt-check", headers=h).json()["rows"] == []


def test_digest_mentions_a_recent_mismatch(client, jazz):
    from app.services import market
    h, hid = jazz
    pid, (mang, _), now = seed(client, h, hid)
    buy(pid, hid, mang, now - timedelta(days=1), "14.00")
    with SessionLocal() as db:
        text = market.digest(db, hid)
    assert text and "receipt 14.00 vs 12.00 online at Mangusa Hypermarket B.V." in text


def test_receipt_check_is_private_to_the_household(client, jazz):
    _, hid = jazz
    assert client.get(f"/api/households/{hid}/shopping/market/receipt-check").status_code == 401
