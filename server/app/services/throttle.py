"""Brake on password guessing (login and invite-join).

Failures are counted in memory, per process, in a sliding window. Three buckets, because
any single key can be dodged or abused:

* address + email: 5 failures -> blocked (a fat-fingered family member only hurts themselves);
* address: 20 failures -> blocked (one source spraying many emails);
* email alone: 40 failures -> blocked (a botnet or spoofed address cannot get past this;
  high enough that a stranger cannot lock the household out with a handful of tries).

A success clears the address+email bucket. A restart clears everything, which is fine for a
brake (the server runs one worker; argon2 already makes each guess slow).
"""
import logging
import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException, Request

WINDOW = 15 * 60
LIMITS = {"pair": 5, "ip": 20, "email": 40}

log = logging.getLogger("kasita.throttle")
_lock = threading.Lock()
_fails: dict[str, deque] = defaultdict(deque)


def client_ip(request: Request) -> str:
    """The caller's address, for throttling.

    Kasita is only reachable through the Cloudflare Tunnel, and Cloudflare always overwrites
    CF-Connecting-IP with the address it saw, so that header can't be forged. X-Real-IP is only
    trustworthy behind an nginx that overwrites it (the old home setup); X-Forwarded-For never is.
    """
    return (request.headers.get("cf-connecting-ip") or request.headers.get("x-real-ip")
            or (request.client.host if request.client else "?"))


def _keys(request: Request, email: str) -> dict[str, str]:
    ip, email = client_ip(request), email.strip().lower()[:200]
    return {"pair": f"pair|{ip}|{email}", "ip": f"ip|{ip}", "email": f"email|{email}"}


def _prune(q: deque, now: float) -> None:
    while q and q[0] <= now - WINDOW:
        q.popleft()


def check(request: Request, email: str) -> None:
    """Raise 429 (with Retry-After) when this caller has failed too often recently."""
    now = time.monotonic()
    wait = 0
    with _lock:
        for kind, key in _keys(request, email).items():
            q = _fails.get(key)
            if not q:
                continue
            _prune(q, now)
            if len(q) >= LIMITS[kind]:
                wait = max(wait, int(q[0] + WINDOW - now) + 1)
            if not q:
                _fails.pop(key, None)
    if wait:
        raise HTTPException(429, "Too many failed attempts, try again later", headers={"Retry-After": str(wait)})


def mask(email: str) -> str:
    name, _, domain = email.strip().lower().partition("@")
    return f"{name[:1]}***@{domain}" if domain else f"{name[:1]}***"


def notify(kind: str, ip: str, email: str) -> None:
    """Tell the household's ntfy topic that a bucket just filled up (once per window, so no flood).
    Runs in its own thread: the sign-in answer never waits for it, and a push failure is only logged."""
    pair_msg = (f"Sign-in blocked for 15 minutes: 5 wrong passwords for {mask(email)} from {ip}. "
                "If that was one of you, nothing else to do.")
    title, msg, tags, prio = {
        "pair": ("Kasita sign-in blocked", pair_msg, "lock", "default"),
        "ip": ("Kasita: password guessing?", f"{ip} tried 20 wrong passwords across several accounts. Blocked for 15 minutes.",
                "warning", "high"),
        "email": ("Kasita: password guessing?", f"Many addresses are guessing the password of {mask(email)}. "
                  "That account is blocked for 15 minutes.", "rotating_light", "high"),
    }[kind]

    def send() -> None:
        try:
            from . import digest
            digest.send(title, msg, tags=tags, priority=prio)
        except Exception as e:  # noqa: BLE001  (an alert must never break sign-in)
            log.warning("sign-in alert not sent (%s)", e.__class__.__name__)
    threading.Thread(target=send, daemon=True).start()


def fail(request: Request, email: str) -> None:
    now = time.monotonic()
    just_filled = []
    with _lock:
        for kind, key in _keys(request, email).items():
            _fails[key].append(now)
            if len(_fails[key]) == LIMITS[kind]:
                just_filled.append(kind)
        if len(_fails) > 5000:  # bound memory against a flood of made-up emails
            for k in [k for k, q in _fails.items() if not q or q[-1] <= now - WINDOW]:
                _fails.pop(k, None)
    for kind in just_filled:
        notify(kind, client_ip(request), email)


def succeed(request: Request, email: str) -> None:
    with _lock:
        _fails.pop(_keys(request, email)["pair"], None)


def reset() -> None:
    with _lock:
        _fails.clear()
