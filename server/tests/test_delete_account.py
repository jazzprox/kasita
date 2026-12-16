"""Deleting your own account: what goes, what stays, and who may ask."""
from pathlib import Path

from sqlalchemy import func, select

from app.config import settings
from app.db import Base, SessionLocal
from app.models import ApiKey, Household, Integration, Membership, RefreshToken, StockEvent, User
from app.services import demo
from tests.conftest import login, make_user

PW = "correct-horse-battery"


def delete(client, h, **body):
    return client.request("DELETE", "/api/auth/me", headers=h, json={"password": PW, **body})


def count(model, *where):
    with SessionLocal() as db:
        return db.scalar(select(func.count()).select_from(model).where(*where))


def rows_of_household(hid):
    with SessionLocal() as db:
        return {t.name: n for t in Base.metadata.sorted_tables if "household_id" in t.c
                if (n := db.scalar(select(func.count()).select_from(t).where(t.c.household_id == hid)))}


def stocked(client, h, hid):
    base = f"/api/households/{hid}"
    p = client.post(f"{base}/products", headers=h, json={"name": "Rice", "barcodes": ["5449000000996"]}).json()["id"]
    client.post(f"{base}/stock/purchase", headers=h, json={"product_id": p, "quantity": 2, "unit_price": "3.00"})
    client.post(f"{base}/shopping", headers=h, json={"product_id": p})
    client.post(f"{base}/recipes", headers=h, json={"title": "Rice bowl", "uses": ["Rice"], "missing": ["egg"]})
    client.post(f"{base}/api-keys", headers=h, json={"name": "widget", "read_only": True})
    return p


def join(client, owner_h, hid, email="mom@example.com"):
    token = client.post(f"/api/households/{hid}/invites", headers=owner_h).json()["token"]
    r = client.post("/api/auth/accept-invite", json={"token": token, "email": email, "name": "Mom", "password": PW})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


def test_a_member_leaves_and_the_household_keeps_its_data_without_their_name(client, jazz):
    h, hid = jazz
    mom = join(client, h, hid)
    p = stocked(client, h, hid)
    client.post(f"/api/households/{hid}/stock/purchase", headers=mom, json={"product_id": p, "quantity": 1})
    events_before = count(StockEvent, StockEvent.household_id == hid)
    mom_id = client.get("/api/auth/me", headers=mom).json()["id"]
    assert client.get("/api/auth/me/deletion", headers=mom).json() == {"households": [], "last_admin": False}
    assert delete(client, mom).status_code == 204
    assert count(User, User.id == mom_id) == 0 and count(Membership, Membership.user_id == mom_id) == 0
    assert count(RefreshToken, RefreshToken.user_id == mom_id) == 0
    assert count(StockEvent, StockEvent.household_id == hid) == events_before          # no row removed
    assert count(StockEvent, StockEvent.user_id == mom_id) == 0                        # only the name is gone
    assert client.get("/api/auth/me", headers=mom).status_code == 401
    assert client.post("/api/auth/login", json={"email": "mom@example.com", "password": PW}).status_code == 401
    assert client.get(f"/api/households/{hid}/products", headers=h).status_code == 200


def test_a_sole_owner_must_say_the_household_goes_too(client, jazz):
    h, hid = jazz
    join(client, h, hid)
    stocked(client, h, hid)
    preview = client.get("/api/auth/me/deletion", headers=h).json()
    assert preview["households"] == [{"id": hid, "name": "Jazz", "other_members": 1}]
    r = delete(client, h)
    assert r.status_code == 409 and "only owner" in r.json()["detail"]
    assert rows_of_household(hid)["products"] == 1                                     # nothing happened


def test_deleting_with_the_household_leaves_no_row_or_file_of_it(client, jazz):
    h, hid = jazz
    mom = join(client, h, hid)
    stocked(client, h, hid)
    other = login(client, *make_user("gigi@example.com", PW, "Gigi"))
    other_hid = client.post("/api/households", headers=other, json={"name": "Gigi"}).json()["id"]
    stocked(client, other, other_hid)
    kept = rows_of_household(other_hid)
    with SessionLocal() as db:
        db.add(Integration(household_id=hid, kind="chatgpt", data={"secret": "sealed"}))
        db.commit()
    photo = Path(settings.upload_dir) / "receipts" / hid / "r.jpg"
    photo.parent.mkdir(parents=True, exist_ok=True)
    photo.write_bytes(b"x")
    assert delete(client, h, delete_households=True).status_code == 204
    assert rows_of_household(hid) == {} and count(Household, Household.id == hid) == 0
    assert count(Integration) == 0 and not photo.parent.exists()
    assert rows_of_household(other_hid) == kept                                        # nobody else's data
    assert count(ApiKey, ApiKey.household_id == hid) == 0
    assert client.get(f"/api/households/{hid}/products", headers=mom).status_code == 404  # still signed in, no household
    assert count(User, User.email == "mom@example.com") == 1


def test_wrong_password_api_keys_and_strangers_cannot_delete(client, jazz):
    h, hid = jazz
    key = client.post(f"/api/households/{hid}/api-keys", headers=h, json={"name": "agent"}).json()["key"]
    body = {"password": PW, "delete_households": True}
    assert client.request("DELETE", "/api/auth/me", json=body).status_code == 401
    assert client.request("DELETE", "/api/auth/me", headers={"X-API-Key": key}, json=body).status_code == 403
    assert client.get("/api/auth/me/deletion", headers={"X-API-Key": key}).status_code == 403
    for _ in range(5):
        assert delete(client, h, password="wrong-password-1", delete_households=True).status_code == 400
    assert delete(client, h, delete_households=True).status_code == 429              # guessing is braked
    assert count(User) == 1


def test_the_only_administrator_cannot_leave_others_behind(client, jazz):
    h, _ = jazz
    with SessionLocal() as db:
        db.scalar(select(User)).is_admin = True
        db.commit()
    make_user("gigi@example.com", PW, "Gigi")
    r = delete(client, h, delete_households=True)
    assert r.status_code == 409 and "administrator" in r.json()["detail"]


def test_demo_account_is_seeded_can_be_reseeded_and_never_replaces_a_real_one(client, jazz):
    with SessionLocal() as db:
        first = demo.seed(db, "play-review@example.com")
    h = login(client, "play-review@example.com", first)
    hid = client.get("/api/households", headers=h).json()[0]["id"]
    assert len(client.get(f"/api/households/{hid}/products", headers=h).json()) == len(demo.PRODUCTS)
    assert client.get(f"/api/households/{hid}/shopping", headers=h).json()
    assert client.get(f"/api/households/{hid}/integrations/chatgpt", headers=h).json().get("connected") is False
    with SessionLocal() as db:
        second = demo.seed(db, "play-review@example.com")
    assert second != first and count(User, User.email == "play-review@example.com") == 1
    assert count(Household, Household.name == demo.HOUSEHOLD) == 1
    with SessionLocal() as db:
        try:
            demo.seed(db, "jazz@example.com")
        except ValueError:
            pass
        else:
            raise AssertionError("a real account was replaced")
    assert count(User, User.email == "jazz@example.com") == 1
