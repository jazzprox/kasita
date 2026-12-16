"""Deleting a household, and deleting your own account (a Google Play requirement, and ordinary CRUD).

A household that would be left without an owner goes with the account, but only when the caller says so: its
members' data is in it. Everything else a departing member added stays for the others, with their name removed.
The stock event log is never rewritten: rows of a surviving household keep existing and only lose who did it."""
import shutil
from pathlib import Path

from sqlalchemy import delete, select, update
from sqlalchemy.orm import Session

from ..config import settings
from ..db import Base
from ..models import ApiKey, Bill, Household, Invite, Membership, Receipt, RefreshToken, ShoppingItem, StockEvent, User

# tables without their own household_id: (table, column, parent table)
_CHILDREN = {"receipt_lines": ("receipt_id", "receipts"), "recipe_ingredients": ("recipe_id", "recipes")}
# columns that only say WHO did something in a household
_ACTOR_COLUMNS = ((StockEvent, StockEvent.user_id), (ShoppingItem, ShoppingItem.added_by),
                  (Receipt, Receipt.uploaded_by), (Bill, Bill.uploaded_by))


def doomed_households(db: Session, user: User) -> list[tuple[Household, int]]:
    """Households that cannot outlive this account (no other owner), with how many OTHER people are in each."""
    out = []
    for m in db.scalars(select(Membership).where(Membership.user_id == user.id)):
        others = list(db.scalars(select(Membership).where(Membership.household_id == m.household_id,
                                                          Membership.user_id != user.id)))
        if not any(o.role == "owner" for o in others):
            out.append((m.household, len(others)))
    return out


def is_last_admin(db: Session, user: User) -> bool:
    """The only server administrator, while other people still use this server."""
    if not user.is_admin:
        return False
    others = list(db.scalars(select(User).where(User.id != user.id)))
    return bool(others) and not any(o.is_admin for o in others)


def delete_household(db: Session, household_id: str) -> None:
    """Every row of the household, children first. Photos are removed by `remove_files` after the commit."""
    for table in reversed(Base.metadata.sorted_tables):
        if table.name in _CHILDREN:
            column, parent = _CHILDREN[table.name]
            p = Base.metadata.tables[parent]
            db.execute(table.delete().where(table.c[column].in_(select(p.c.id).where(p.c.household_id == household_id))))
        elif "household_id" in table.c:
            db.execute(table.delete().where(table.c.household_id == household_id))
    db.execute(delete(Household).where(Household.id == household_id))


def remove_files(household_id: str) -> None:
    for kind in ("receipts", "products", "bills"):
        shutil.rmtree(Path(settings.upload_dir) / kind / household_id, ignore_errors=True)


def delete_account(db: Session, user: User) -> list[str]:
    """Delete the user and the households that go with them; returns the ids of those households.
    The caller checks the password, the confirmation and `is_last_admin`, then commits."""
    gone = [h.id for h, _ in doomed_households(db, user)]
    for hid in gone:
        delete_household(db, hid)
    for model, column in _ACTOR_COLUMNS:
        db.execute(update(model).where(column == user.id).values({column.key: None}))
    for h in db.scalars(select(Household).where(Household.name == f"{user.name}'s household")):
        h.name = "Household"  # the name we made from theirs when they joined
    for model, column in ((Membership, Membership.user_id), (RefreshToken, RefreshToken.user_id),
                          (ApiKey, ApiKey.user_id), (Invite, Invite.created_by)):
        db.execute(delete(model).where(column == user.id))
    db.execute(delete(User).where(User.id == user.id))
    db.expire_all()
    return gone
