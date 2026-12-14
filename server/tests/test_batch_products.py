"""products_out() builds the product list in a handful of queries. It must return exactly what the per-product
helpers (nutrition, in_stock, forecast, shareable_barcode) say, and the query count must not grow with the
number of products (it used to be ~7 per product: 102 products = 700 queries)."""
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal

from sqlalchemy import event, func, select

from app.db import SessionLocal, engine
from app.models import BarcodeCache, Product, ProductBarcode, StockEntry, StockEvent
from app.routers import products as pr
from app.services import contribute as contrib
from app.services import stock as svc


def _product(db, hid, name, barcodes=(), **kw):
    p = Product(household_id=hid, name=name, **kw)
    db.add(p)
    db.flush()
    for b in barcodes:
        db.add(ProductBarcode(household_id=hid, product_id=p.id, barcode=b))
    return p


def _stock(db, hid, p, qty, due=None):
    db.add(StockEntry(household_id=hid, product_id=p.id, quantity=Decimal(qty), best_before=due))


def _use(db, hid, p, qty, days_ago, kind="consume"):
    db.add(StockEvent(household_id=hid, product_id=p.id, kind=kind, quantity=Decimal(qty),
                      at=datetime.now(timezone.utc) - timedelta(days=days_ago)))


def _reference(db, p):
    """What the old per-product code returned for the computed fields, built from the helpers that still exist."""
    nxt = db.scalar(select(func.min(svc.StockEntry.best_before)).where(
        svc.StockEntry.product_id == p.id, svc.StockEntry.quantity > 0))
    fc = svc.forecast(db, p)
    return {**pr.nutrition(db, p), "weighed": any(b.barcode.startswith("W") for b in p.barcodes),
            "barcodes": [b.barcode for b in p.barcodes], "in_stock": svc.in_stock(db, p.id), "next_best_before": nxt,
            "shareable": contrib.shareable_barcode(db, p) is not None,
            "runs_out_in_days": round(fc[1], 1) if fc else None, "photo_source": pr._photo_source(p.image_url),
            "can_restore_photo": bool(p.db_image_url and p.image_url != p.db_image_url)}


def test_batch_matches_the_per_product_helpers(client, jazz):
    _, hid = jazz
    with SessionLocal() as db:
        db.add_all([BarcodeCache(barcode="111", found=True, nutriscore="b", nova=None, nutrients={"sugars": 3}),
                    BarcodeCache(barcode="112", found=True, nutriscore="b", nova=None),
                    BarcodeCache(barcode="223", found=True, nutriscore=None, nova=3),
                    BarcodeCache(barcode="334", found=False),
                    BarcodeCache(barcode="335", found=False)])
        a = _product(db, hid, "Rated, stocked, forecast", ["111"], image_url="http://x/api/product-images/h/a.jpg",
                     db_image_url="http://off/a.jpg")
        _stock(db, hid, a, 6, date(2027, 1, 5))
        _stock(db, hid, a, 4, date(2026, 12, 1))
        _stock(db, hid, a, 0, date(2026, 1, 1))                       # used up: must not count
        _use(db, hid, a, 4, 40)
        _use(db, hid, a, 4, 20, kind="spoil")
        b = _product(db, hid, "Nothing at all")
        c = _product(db, hid, "Deli label", ["W42"])
        _stock(db, hid, c, 1.5)
        d = _product(db, hid, "Two barcodes merge", ["334", "112", "223"])   # nutriscore from one, nova from another
        e = _product(db, hid, "Unknown barcode", ["999"], image_url="http://off/e.jpg")
        f = _product(db, hid, "Too little history", ["335"], archived=True)
        _stock(db, hid, f, 2)
        _use(db, hid, f, 1, 5)                                          # one use only: no forecast
        g = _product(db, hid, "Under 14 days", ["224"])
        _stock(db, hid, g, 3)
        _use(db, hid, g, 1, 8)
        _use(db, hid, g, 1, 4)
        h = _product(db, hid, "Old events ignored")
        _stock(db, hid, h, 2)
        _use(db, hid, h, 5, 200)                                        # outside the 120 days
        _use(db, hid, h, 5, 190)
        db.commit()
        products = list(db.scalars(select(Product).where(Product.household_id == hid).order_by(Product.name)))
        got = {o.name: o for o in pr.products_out(db, products)}
        assert len(got) == 8
        checked_forecast = 0
        for p in products:
            want, o = _reference(db, p), got[p.name]
            for k, v in want.items():
                assert getattr(o, k) == v, (p.name, k, getattr(o, k), v)
            checked_forecast += o.runs_out_in_days is not None
        assert checked_forecast == 1                                   # only product A has enough history
        assert got["Two barcodes merge"].nutriscore == "b" and got["Two barcodes merge"].nova == 3
        assert got["Deli label"].weighed is True and got["Deli label"].nutriscore is None
        assert got["Rated, stocked, forecast"].in_stock == Decimal(10)
        assert got["Rated, stocked, forecast"].next_best_before == date(2026, 12, 1)
        assert pr.products_out(db, []) == []


def _count_queries():
    n = [0]

    def hook(*_a, **_k):
        n[0] += 1
    event.listen(engine, "before_cursor_execute", hook)
    return n, lambda: event.remove(engine, "before_cursor_execute", hook)


def _fill(hid, count, start=0):
    with SessionLocal() as db:
        for i in range(start, start + count):
            p = _product(db, hid, f"Product {i:03d}", [f"40000{i:05d}"])
            _stock(db, hid, p, 2, date(2027, 1, 1))
            _use(db, hid, p, 1, 30)
            _use(db, hid, p, 1, 10)
        db.commit()


def test_query_count_does_not_grow_with_the_number_of_products(client, jazz):
    h, hid = jazz
    base = f"/api/households/{hid}"
    _fill(hid, 6)
    counts = {}
    for label, total in (("few", 6), ("many", 60)):
        if total > 6:
            _fill(hid, total - 6, start=6)
        for path in ("/products", "/stock"):
            n, stop = _count_queries()
            r = client.get(base + path, headers=h)
            stop()
            assert r.status_code == 200 and len(r.json()) == total, (path, len(r.json()))
            counts[(label, path)] = n[0]
    for path in ("/products", "/stock"):
        # ten times the products, the same number of queries (the old code added ~7-8 per product)
        assert counts[("many", path)] == counts[("few", path)], counts
        assert counts[("many", path)] < 30, counts
