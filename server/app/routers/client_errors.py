"""The app reports its own crashes here; the server forwards them to GlitchTip (see observability.py).

Why through the server: a DSN inside the app would be public, so anyone could flood the error tracker. This route needs a
signed-in session (never an API key), is capped per user, and always answers 204: reporting a crash must never itself
fail or make the app retry."""
import threading
import time
from collections import defaultdict, deque

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field

from ..deps import Caller, get_caller
from ..observability import MAX_MESSAGE, MAX_STACK, client_error_event, report_client_error

router = APIRouter(prefix="/api/client-errors", tags=["meta"])

PER_USER_PER_HOUR = 20
_lock = threading.Lock()
_sent: dict[str, deque] = defaultdict(deque)


class ClientErrorIn(BaseModel):
    message: str = Field(max_length=MAX_MESSAGE * 4)
    stack: str = Field(default="", max_length=MAX_STACK * 4)
    kind: str = Field(default="flutter", max_length=20)          # flutter | platform
    app_version: str = Field(default="", max_length=40)
    platform: str = Field(default="", max_length=20)


def _allow(user_id: str) -> bool:
    now = time.monotonic()
    with _lock:
        q = _sent[user_id]
        while q and q[0] <= now - 3600:
            q.popleft()
        if len(q) >= PER_USER_PER_HOUR:
            return False
        q.append(now)
        return True


@router.post("", status_code=204)
def report(body: ClientErrorIn, caller: Caller = Depends(get_caller)):
    if caller.api_key_household is not None or not _allow(caller.user.id):
        return
    try:
        report_client_error(client_error_event(body.message, body.stack, body.kind, body.app_version, body.platform))
    except Exception:  # noqa: BLE001  (never let the report itself fail the app)
        pass
