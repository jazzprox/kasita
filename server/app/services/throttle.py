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
import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException, Request

WINDOW = 15 * 60
LIMITS = {"pair": 5, "ip": 20, "email": 40}

_lock = threading.Lock()
_fails: dict[str, deque] = defaultdict(deque)


def client_ip(request: Request) -> str:
    """nginx overwrites X-Real-IP with the address it saw; X-Forwarded-For can be forged by the caller."""
    return request.headers.get("x-real-ip") or (request.client.host if request.client else "?")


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


def fail(request: Request, email: str) -> None:
    now = time.monotonic()
    with _lock:
        for key in _keys(request, email).values():
            _fails[key].append(now)
        if len(_fails) > 5000:  # bound memory against a flood of made-up emails
            for k in [k for k, q in _fails.items() if not q or q[-1] <= now - WINDOW]:
                _fails.pop(k, None)


def succeed(request: Request, email: str) -> None:
    with _lock:
        _fails.pop(_keys(request, email)["pair"], None)


def reset() -> None:
    with _lock:
        _fails.clear()
