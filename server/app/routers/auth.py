from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Request
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..config import settings
from ..db import get_db
from ..deps import Caller, current_user, get_caller
from ..models import Household, Invite, Location, Membership, RefreshToken, User
from ..schemas import AcceptInviteIn, ChangePasswordIn, DeleteAccountIn, LoginIn, RefreshIn, TokensOut, UserOut
from ..services import accounts, throttle
from ..security import hash_password, make_access_token, new_token, token_hash, verify_password

router = APIRouter(prefix="/api/auth", tags=["auth"])


def _aware(dt: datetime) -> datetime:
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


def issue_tokens(db: Session, user: User, device: str = "") -> TokensOut:
    refresh = new_token()
    db.add(RefreshToken(user_id=user.id, token_hash=token_hash(refresh), device=device[:120],
                        expires_at=datetime.now(timezone.utc) + timedelta(days=settings.refresh_token_days)))
    db.commit()
    return TokensOut(access_token=make_access_token(user.id), refresh_token=refresh)


@router.post("/login", response_model=TokensOut)
def login(body: LoginIn, request: Request, db: Session = Depends(get_db)):
    throttle.check(request, body.email)
    user = db.scalar(select(User).where(User.email == body.email.strip().lower()))
    if not user or not verify_password(body.password, user.password_hash):
        throttle.fail(request, body.email)
        raise HTTPException(401, "Wrong email or password")
    throttle.succeed(request, body.email)
    return issue_tokens(db, user, body.device)


@router.post("/refresh", response_model=TokensOut)
def refresh(body: RefreshIn, db: Session = Depends(get_db)):
    """Swap a refresh token for a new pair; the old one is revoked (rotation)."""
    row = db.scalar(select(RefreshToken).where(RefreshToken.token_hash == token_hash(body.refresh_token)))
    now = datetime.now(timezone.utc)
    if not row or row.revoked_at or _aware(row.expires_at) < now:
        raise HTTPException(401, "Session expired, sign in again")
    row.revoked_at = now
    user = db.get(User, row.user_id)
    return issue_tokens(db, user, row.device)


@router.post("/change-password", response_model=TokensOut)
def change_password(body: ChangePasswordIn, request: Request, caller: Caller = Depends(get_caller),
                    db: Session = Depends(get_db)):
    """Needs the current password. Signs out every device, then returns a fresh session for this one."""
    if caller.api_key_household:
        raise HTTPException(403, "API keys cannot change a password")
    user = db.get(User, caller.user.id)
    throttle.check(request, user.email)
    if not verify_password(body.current_password, user.password_hash):
        throttle.fail(request, user.email)
        raise HTTPException(400, "Current password is wrong")
    if body.new_password == body.current_password:
        raise HTTPException(400, "The new password must be different")
    user.password_hash = hash_password(body.new_password)
    now = datetime.now(timezone.utc)
    for row in db.scalars(select(RefreshToken).where(RefreshToken.user_id == user.id, RefreshToken.revoked_at.is_(None))):
        row.revoked_at = now
    return issue_tokens(db, user, body.device)


@router.post("/logout", status_code=204)
def logout(body: RefreshIn, db: Session = Depends(get_db)):
    row = db.scalar(select(RefreshToken).where(RefreshToken.token_hash == token_hash(body.refresh_token)))
    if row and not row.revoked_at:
        row.revoked_at = datetime.now(timezone.utc)
        db.commit()


@router.post("/accept-invite", response_model=TokensOut)
def accept_invite(body: AcceptInviteIn, request: Request, db: Session = Depends(get_db)):
    """Join a household with an invite. Creates the account if the email is new."""
    inv = db.scalar(select(Invite).where(Invite.token_hash == token_hash(body.token)))
    if not inv or inv.used_at or _aware(inv.expires_at) < datetime.now(timezone.utc):
        raise HTTPException(400, "This invite is invalid or has expired")
    if not body.email:
        raise HTTPException(422, "Email is required")
    email = body.email.strip().lower()
    user = db.scalar(select(User).where(User.email == email))
    if user:
        throttle.check(request, email)
        if not body.password or not verify_password(body.password, user.password_hash):
            throttle.fail(request, email)
            raise HTTPException(401, "This email already has an account: enter its password to join")
    else:
        if not body.name or not body.password:
            raise HTTPException(422, "Name and a password of at least 10 characters are required")
        user = User(email=email, name=body.name.strip(), password_hash=hash_password(body.password))
        db.add(user)
        db.flush()
    if inv.own_household:
        # a household of their own: same currency as the inviter's, the usual storage places
        from .households import DEFAULT_LOCATIONS
        inviter = db.get(Household, inv.household_id)
        h = Household(name=f"{user.name}'s household", currency=inviter.currency if inviter else "XCG")
        db.add(h)
        db.flush()
        db.add(Membership(user_id=user.id, household_id=h.id, role="owner"))
        for loc, freezer in DEFAULT_LOCATIONS:
            db.add(Location(household_id=h.id, name=loc, is_freezer=freezer))
    else:
        exists = db.scalar(select(Membership).where(Membership.user_id == user.id,
                                                    Membership.household_id == inv.household_id))
        if not exists:
            db.add(Membership(user_id=user.id, household_id=inv.household_id, role="member"))
    inv.used_at = datetime.now(timezone.utc)
    db.commit()
    return issue_tokens(db, user, "invite")


@router.get("/me", response_model=UserOut)
def me(user: User = Depends(current_user)):
    return user


def _own_session(caller: Caller = Depends(get_caller)) -> Caller:
    if caller.api_key_household:
        raise HTTPException(403, "API keys cannot delete an account")
    return caller


@router.get("/me/deletion")
def deletion_preview(caller: Caller = Depends(_own_session), db: Session = Depends(get_db)):
    """What deleting this account would take with it: households with no other owner, and who else is in them."""
    return {"households": [{"id": h.id, "name": h.name, "other_members": n}
                           for h, n in accounts.doomed_households(db, caller.user)],
            "last_admin": accounts.is_last_admin(db, caller.user)}


@router.delete("/me", status_code=204)
def delete_me(body: DeleteAccountIn, request: Request, caller: Caller = Depends(_own_session),
              db: Session = Depends(get_db)):
    """Delete your own account. Needs the password; `delete_households` when a household would be left without
    an owner. Signs out every device and removes your agent and widget keys."""
    user = db.get(User, caller.user.id)
    throttle.check(request, user.email)
    if not verify_password(body.password, user.password_hash):
        throttle.fail(request, user.email)
        raise HTTPException(400, "Current password is wrong")
    if accounts.is_last_admin(db, user):
        raise HTTPException(409, "You are the only server administrator. Make someone else an administrator first.")
    if accounts.doomed_households(db, user) and not body.delete_households:
        raise HTTPException(409, "You are the only owner of a household. Confirm that it may be deleted too.")
    gone = accounts.delete_account(db, user)
    db.commit()
    for hid in gone:
        accounts.remove_files(hid)
