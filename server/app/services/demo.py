"""A demo household with made-up data, for app-store reviewers. No real household data, no AI connection.

Re-runnable: it replaces the demo account and its household, and refuses to touch any account that is not
obviously the demo one."""
import secrets
import string
from datetime import date, timedelta
from decimal import Decimal

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import Household, Location, MealPlan, Membership, Product, ProductBarcode, Recipe, RecipeIngredient, \
    ShoppingItem, Store, User
from ..routers.households import DEFAULT_LOCATIONS
from ..security import hash_password
from . import accounts
from . import stock as stock_svc

HOUSEHOLD = "Demo household"
NAME = "Play Reviewer"

# name, brand, category, location, stock, price, best-before in days, barcode, minimum
PRODUCTS = [
    ("Whole milk 1 L", "Demo Dairy", "Dairy & eggs", "Fridge", 2, "3.25", 6, None, 1),
    ("Eggs 12-count", "Demo Farm", "Dairy & eggs", "Fridge", 1, "7.50", 14, None, 0),
    ("Gouda cheese 500 g", "Demo Dairy", "Dairy & eggs", "Fridge", 1, "12.10", 30, None, 0),
    ("Chicken breast 1 kg", None, "Meat & fish", "Freezer", 2, "11.95", 90, None, 0),
    ("Basmati rice 1 kg", "Demo Foods", "Pantry", "Pantry", 2, "6.40", 400, None, 0),
    ("Spaghetti 500 g", "Demo Foods", "Pantry", "Pantry", 3, "2.80", 500, None, 0),
    ("Canned tomatoes 400 g", "Demo Foods", "Pantry", "Pantry", 4, "2.15", 300, None, 0),
    ("Coca-Cola 330 ml", "Coca-Cola", "Drinks", "Pantry", 6, "1.50", 120, "5449000000996", 0),
    ("Bananas", None, "Fruit & vegetables", "Pantry", 5, "0.60", 2, None, 0),
    ("Olive oil 500 ml", "Demo Foods", "Pantry", "Pantry", 0, "14.90", None, None, 1),
]


def seed(db: Session, email: str) -> str:
    """Create (or recreate) the demo account. Returns its new password."""
    email = email.strip().lower()
    old = db.scalar(select(User).where(User.email == email))
    if old:
        theirs = [m.household for m in db.scalars(select(Membership).where(Membership.user_id == old.id))]
        if old.is_admin or old.name != NAME or any(h.name != HOUSEHOLD or len(h.members) > 1 for h in theirs):
            raise ValueError("That account is not a demo account: refusing to replace it")
        gone = accounts.delete_account(db, old)
        db.commit()
        for hid in gone:
            accounts.remove_files(hid)
    password = "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(16))
    user = User(email=email, name=NAME, password_hash=hash_password(password))
    h = Household(name=HOUSEHOLD, currency="XCG", grocery_budget=Decimal(600))
    db.add_all([user, h])
    db.flush()
    db.add(Membership(user_id=user.id, household_id=h.id, role="owner"))
    places = {name: Location(household_id=h.id, name=name, is_freezer=freezer) for name, freezer in DEFAULT_LOCATIONS}
    store = Store(household_id=h.id, name="Demo Supermarket")
    db.add_all([*places.values(), store])
    db.flush()
    today = date.today()
    made = {}
    for name, brand, category, where, qty, price, days, barcode, minimum in PRODUCTS:
        p = Product(household_id=h.id, name=name, brand=brand, category=category, default_location_id=places[where].id,
                    min_stock=Decimal(minimum))
        if barcode:
            p.barcodes.append(ProductBarcode(household_id=h.id, barcode=barcode))
        db.add(p)
        db.flush()
        made[name] = p
        if qty:
            stock_svc.purchase(db, h.id, user.id, p, Decimal(qty + 1), unit_price=Decimal(price), store_id=store.id,
                               location_id=places[where].id,
                               best_before=today + timedelta(days=days) if days else None,
                               purchased_at=today - timedelta(days=3))
            stock_svc.consume(db, h.id, user.id, p, Decimal(1))
    for name in ("Olive oil 500 ml", "Whole milk 1 L"):
        db.add(ShoppingItem(household_id=h.id, product_id=made[name].id, name=name, added_by=user.id))
    db.add(ShoppingItem(household_id=h.id, name="Fresh basil", added_by=user.id))
    recipe = Recipe(household_id=h.id, title="Tomato spaghetti", minutes=25,
                    steps=["Boil the pasta.", "Simmer the tomatoes with olive oil.", "Mix and serve."])
    for n, name in enumerate(("Spaghetti 500 g", "Canned tomatoes 400 g", "Olive oil 500 ml")):
        recipe.ingredients.append(RecipeIngredient(position=n, name=name, product_id=made[name].id, quantity=Decimal(1)))
    db.add(recipe)
    db.flush()
    db.add(MealPlan(household_id=h.id, day=today + timedelta(days=1), recipe_id=recipe.id))
    db.commit()
    return password
