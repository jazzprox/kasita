from tests.conftest import login, make_user

BAD = {"email": "jazz@example.com", "password": "wrong-password-x"}


def attempt(client, ip="10.0.0.1", **over):
    return client.post("/api/auth/login", json={**BAD, **over}, headers={"X-Real-IP": ip})


def test_five_wrong_passwords_block_that_address_and_email(client):
    make_user()
    for _ in range(5):
        assert attempt(client).status_code == 401
    r = attempt(client)
    assert r.status_code == 429
    assert int(r.headers["Retry-After"]) > 0
    # even the right password is refused while blocked
    good = client.post("/api/auth/login", json={"email": "jazz@example.com", "password": "correct-horse-battery"},
                       headers={"X-Real-IP": "10.0.0.1"})
    assert good.status_code == 429


def test_other_address_can_still_sign_in(client):
    make_user()
    for _ in range(6):
        attempt(client)
    ok = client.post("/api/auth/login", json={"email": "jazz@example.com", "password": "correct-horse-battery"},
                     headers={"X-Real-IP": "10.0.0.2"})
    assert ok.status_code == 200


def test_success_clears_the_count(client):
    make_user()
    for _ in range(4):
        attempt(client)
    assert client.post("/api/auth/login", json={"email": "jazz@example.com", "password": "correct-horse-battery"},
                       headers={"X-Real-IP": "10.0.0.1"}).status_code == 200
    for _ in range(4):
        assert attempt(client).status_code == 401


def test_one_address_spraying_many_emails_is_blocked(client):
    for i in range(20):
        assert attempt(client, email=f"nobody{i}@example.com").status_code == 401
    assert attempt(client, email="another@example.com").status_code == 429


def test_forged_forwarded_for_does_not_dodge_the_email_cap(client):
    make_user()
    for i in range(40):
        client.post("/api/auth/login", json=BAD, headers={"X-Real-IP": f"10.1.0.{i}"})
    ok = client.post("/api/auth/login", json={"email": "jazz@example.com", "password": "correct-horse-battery"},
                     headers={"X-Real-IP": "10.9.9.9"})
    assert ok.status_code == 429


def test_change_password_guessing_is_braked_too(client):
    h = login(client, *make_user())
    body = {"current_password": "nope-nope-nope", "new_password": "a-brand-new-password"}
    for _ in range(5):
        assert client.post("/api/auth/change-password", json=body, headers=h).status_code == 400
    assert client.post("/api/auth/change-password", json=body, headers=h).status_code == 429


def test_invite_join_password_guessing_is_braked(client):
    make_user()
    for _ in range(5):
        r = client.post("/api/auth/accept-invite", json={"token": "x", "email": "jazz@example.com", "password": "bad-bad-bad-1"})
        assert r.status_code == 400  # invalid invite: not counted as a guess
    assert throttled_after_guesses(client) is True


def throttled_after_guesses(client):
    from datetime import datetime, timedelta, timezone

    from app.db import SessionLocal
    from app.models import Household, Invite, Membership, User
    from app.security import new_token, token_hash
    with SessionLocal() as db:
        owner = db.query(User).first()
        h = Household(name="H", currency="XCG")
        db.add(h)
        db.flush()
        db.add(Membership(user_id=owner.id, household_id=h.id, role="owner"))
        tokens = []
        for _ in range(7):
            t = new_token()
            tokens.append(t)
            db.add(Invite(household_id=h.id, token_hash=token_hash(t), created_by=owner.id,
                          expires_at=datetime.now(timezone.utc) + timedelta(days=1)))
        db.commit()
    codes = [client.post("/api/auth/accept-invite", json={"token": t, "email": "jazz@example.com", "password": "bad-bad-bad-1"}).status_code
             for t in tokens]
    return codes == [401] * 5 + [429] * 2


def test_the_owner_is_told_once_when_a_block_starts(client, monkeypatch):
    from app.services import throttle
    sent = []
    monkeypatch.setattr(throttle, "notify", lambda kind, ip, email: sent.append((kind, ip, email)))
    make_user()
    for _ in range(8):
        attempt(client)
    assert sent == [("pair", "10.0.0.1", "jazz@example.com")]       # at the 5th failure only, not on every refusal
    for i in range(20):
        attempt(client, ip="10.0.0.9", email=f"nobody{i}@example.com")
    assert ("ip", "10.0.0.9", "nobody19@example.com") in sent


def test_the_alert_text_hides_most_of_the_address_and_a_failed_push_is_harmless(monkeypatch):
    from app.services import digest, throttle
    assert throttle.mask("Jazz@Example.com") == "j***@example.com"
    posts = []
    monkeypatch.setattr(digest, "send", lambda title, msg, **k: posts.append((title, msg, k)))
    throttle.notify("pair", "10.0.0.1", "jazz@example.com")
    import time
    for _ in range(50):
        if posts:
            break
        time.sleep(0.05)
    assert posts and "j***@example.com" in posts[0][1] and "jazz@" not in posts[0][1] and posts[0][2]["tags"] == "lock"

    def boom(*a, **k):
        raise RuntimeError("ntfy is down")
    monkeypatch.setattr(digest, "send", boom)
    throttle.notify("ip", "10.0.0.1", "x@example.com")   # must not raise


def test_cloudflare_address_wins_over_a_forged_x_real_ip(client):
    """Behind the Cloudflare Tunnel there's no nginx: a caller can send any X-Real-IP, but not CF-Connecting-IP."""
    make_user()
    for i in range(21):  # a new email and a new forged X-Real-IP every time: only the address bucket (20) can block
        r = client.post("/api/auth/login", json={"email": f"nobody{i}@example.com", "password": "x"},
                        headers={"CF-Connecting-IP": "203.0.113.9", "X-Real-IP": f"10.9.0.{i}"})
    assert r.status_code == 429
    ok = client.post("/api/auth/login", json={"email": "jazz@example.com", "password": "correct-horse-battery"},
                     headers={"CF-Connecting-IP": "203.0.113.10", "X-Real-IP": "10.9.0.0"})
    assert ok.status_code == 200
