"""Admin commands. There is no public sign-up, so the first account starts here.

    python -m app.cli create-admin --email you@example.com --name "Jazz" [--household "Jazz"]

Prints a generated password once. Everyone else joins through household invites.

    python -m app.cli geocode-stores [--redo]

Puts stores on the map from their address (OpenStreetMap Nominatim).
"""
import argparse
import secrets
import string
import sys

from sqlalchemy import select

from .db import Base, SessionLocal, engine
from .models import Household, Location, Membership, User
from .routers.households import DEFAULT_LOCATIONS
from .security import hash_password


def create_admin(email: str, name: str, household: str | None) -> None:
    Base.metadata.create_all(engine)
    email = email.strip().lower()
    with SessionLocal() as db:
        if db.scalar(select(User).where(User.email == email)):
            sys.exit(f"{email} already has an account")
        alphabet = string.ascii_letters + string.digits
        password = "".join(secrets.choice(alphabet) for _ in range(20))
        user = User(email=email, name=name, password_hash=hash_password(password), is_admin=True)
        db.add(user)
        db.flush()
        if household:
            h = Household(name=household)
            db.add(h)
            db.flush()
            db.add(Membership(user_id=user.id, household_id=h.id, role="owner"))
            for loc, freezer in DEFAULT_LOCATIONS:
                db.add(Location(household_id=h.id, name=loc, is_freezer=freezer))
        db.commit()
    print(f"created admin {email}")
    print(f"password: {password}")


def demo_seed(email: str) -> None:
    """(Re)create the app-store reviewer's demo account. Only the password goes to stdout."""
    from .services import demo
    with SessionLocal() as db:
        try:
            password = demo.seed(db, email)
        except ValueError as e:
            sys.exit(str(e))
    print(f"demo account {email} ready", file=sys.stderr)
    print(password)


def digest(kind: str, dry_run: bool) -> None:
    """Send the expiry or weekly digest for every household (nothing when there is no news)."""
    from .services import digest as dg
    with SessionLocal() as db:
        for h in db.scalars(select(Household)):
            if not h.ntfy_topic:
                print(f"{h.name}: no notification topic set, skipped")
                continue
            if kind == "expiry":
                msg = dg.expiry_message(dg.expiring(db, h.id))
                title, tags = f"{h.name}: use these soon", "hourglass_flowing_sand"
            elif kind == "waste":
                msg = dg.waste_message(dg.waste(db, h.id, days=30))
                title, tags = f"{h.name}: what the bin got", "wastebasket"
            elif kind == "budget":
                msg = dg.budget_alert(db, h.id)
                title, tags = f"{h.name}: grocery budget", "money_with_wings"
            elif kind == "market":
                from .services import market
                msg = market.digest(db, h.id)
                title, tags = f"{h.name}: online prices", "label"
            elif kind == "securo-month":
                # on the 1st: last month, Securo's grocery payments next to Kasita's receipts
                from datetime import date, timedelta

                from .services import securo, securo_month
                last = (date.today().replace(day=1) - timedelta(days=1)).strftime("%Y-%m")
                if not securo.status(db, h.id)["connected"]:
                    print(f"{h.name}: Securo not connected, skipped")
                    continue
                try:
                    msg = securo_month.monthly_message(securo_month.report(db, h.id, last))
                except securo.SecuroError as e:
                    print(f"{h.name}: Securo failed: {e}")
                    continue
                title, tags = f"{h.name}: last month's groceries", "receipt"
            elif kind == "freezer":
                old = dg.forgotten_in_freezer(db, h.id)
                msg = ("In the freezer for a while:\n" + "\n".join(f"• {x}" for x in old)) if old else None
                title, tags = f"{h.name}: freezer check", "snowflake"
            else:
                from .services.prices import price_changes
                msg = dg.weekly_message(dg.spending(db, h.id, days=7), price_changes(db, h.id, days=7))
                if (w := dg.waste(db, h.id, days=30))["count"]:
                    msg = (msg or "") + "\n" + dg.waste_message(w)
                title, tags = f"{h.name}: groceries this week", "shopping_cart"
            if not msg:
                print(f"{h.name}: nothing to send")
                continue
            print(f"{h.name}:\n{msg}")
            if not dry_run:
                dg.send(title, msg, tags, topic=h.ntfy_topic)


def fill_products() -> None:
    """Once after an upgrade: pack sizes from barcode data / names, and Open Food Facts nutrition for
    barcodes cached before Kasita kept it (re-asked politely, one per second)."""
    import time

    from .models import BarcodeCache, Product
    from .services import barcodes, sizes
    with SessionLocal() as db:
        n = 0
        for p in db.scalars(select(Product).where(Product.size_amount.is_(None))):
            texts = [db.get(BarcodeCache, b.barcode).quantity_text for b in p.barcodes
                     if db.get(BarcodeCache, b.barcode)]
            if p.unit == "pcs" and sizes.fill_size(p, *texts, p.name):
                n += 1
        db.commit()
        print(f"pack sizes filled in: {n}")
        stale = list(db.scalars(select(BarcodeCache.barcode).where(
            BarcodeCache.found.is_(True), BarcodeCache.source == "openfoodfacts",
            BarcodeCache.nutriscore.is_(None), BarcodeCache.nova.is_(None), BarcodeCache.nutrients.is_(None))))
        for code in stale:
            row = barcodes.lookup(db, code, refresh=True)
            print(f"{code}: {row.name} nutri-score={row.nutriscore} nova={row.nova}")
            time.sleep(1)


def market_refresh() -> None:
    """Nightly: ask shops that publish prices online about every barcode here (1 request a second)."""
    from .services import market
    with SessionLocal() as db:
        for retailer in market.RETAILERS:
            print(retailer, market.refresh_all(db, retailer))


def geocode_stores(redo: bool) -> None:
    """Put stores on the map from their address or name (OpenStreetMap Nominatim, 1 request/second)."""
    from .services.geocode import geocode_all
    with SessionLocal() as db:
        for name, result in geocode_all(db, redo=redo):
            print(f"{name}: {result}")


def main() -> None:
    from .config import settings
    from .observability import init_error_reporting
    init_error_reporting(settings.sentry_dsn, environment="production-cli")  # a failed nightly job is reported too
    ap = argparse.ArgumentParser(prog="kasita")
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("create-admin")
    c.add_argument("--email", required=True)
    c.add_argument("--name", required=True)
    c.add_argument("--household")
    m = sub.add_parser("demo-seed", help="create the reviewer's demo account and household (prints the password)")
    m.add_argument("--email", required=True)
    d = sub.add_parser("digest", help="push the expiry or weekly digest to ntfy")
    d.add_argument("kind", choices=["expiry", "weekly", "freezer", "budget", "waste", "securo-month", "market"])
    d.add_argument("--dry-run", action="store_true")
    g = sub.add_parser("geocode-stores", help="find stores without a location on the map (Nominatim)")
    g.add_argument("--redo", action="store_true", help="also look up stores found before (never hand-placed ones)")
    sub.add_parser("market-refresh", help="refresh online shop prices for every barcode (nightly)")
    sub.add_parser("fill-products", help="pack sizes + Open Food Facts nutrition for existing products")
    args = ap.parse_args()
    if args.cmd == "create-admin":
        create_admin(args.email, args.name, args.household)
    elif args.cmd == "demo-seed":
        demo_seed(args.email)
    elif args.cmd == "digest":
        digest(args.kind, args.dry_run)
    elif args.cmd == "market-refresh":
        market_refresh()
    elif args.cmd == "fill-products":
        fill_products()
    elif args.cmd == "geocode-stores":
        geocode_stores(args.redo)


if __name__ == "__main__":
    main()
