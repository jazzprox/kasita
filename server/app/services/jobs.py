"""Background jobs for the slow AI calls (reading a photo, "what can I cook", a week plan).

Why: those calls take 10-90 s. Held open as one HTTP request they hit the Cloudflare/nginx
timeouts, die with the phone's screen, and (if the handler is `async`) used to stall the whole
server. With `?background=true` the endpoint answers 202 + a job id at once, the work runs on a
small thread pool with its own database session, and the app polls
GET /api/households/{id}/jobs/{job_id} until it is done or failed.

Jobs live in memory (30 min) and belong to one household. A server restart drops them: the app
sees 404 and offers to try again, which is fine for something the user triggered seconds ago.
Without `background` the endpoints behave exactly as before, so older apps keep working.
"""
import logging
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor

from fastapi import HTTPException
from fastapi.responses import JSONResponse
from sqlalchemy.orm import Session

from ..db import SessionLocal
from . import codex

log = logging.getLogger("kasita.jobs")

TTL = 30 * 60
MAX_JOBS = 200
PER_HOUSEHOLD = 4  # running or queued at once

_pool = ThreadPoolExecutor(max_workers=4, thread_name_prefix="kasita-job")
_lock = threading.Lock()
_jobs: dict[str, dict] = {}


def http_error(e: Exception) -> tuple[int, str]:
    """The status and message the plain endpoint would answer with."""
    if isinstance(e, HTTPException):
        return e.status_code, str(e.detail)
    if isinstance(e, codex.CodexError):
        return 502, str(e)
    if isinstance(e, (ValueError, KeyError)):
        return 422, str(e)
    return 500, "The request failed"


def _run(job_id: str, fn) -> None:
    status, result, error, code = "done", None, None, None
    try:
        with SessionLocal() as db:
            result = fn(db)
    except Exception as e:  # noqa: BLE001  (stored on the job, shown to the user)
        status, (code, error) = "failed", http_error(e)
        if code == 500:
            log.exception("job %s failed", job_id)
            try:
                import sentry_sdk
                sentry_sdk.capture_exception(e)
            except Exception:  # noqa: BLE001
                pass
        else:
            log.info("job %s failed: %s", job_id, error)
    with _lock:
        _jobs[job_id].update(status=status, result=result, error=error, code=code, finished=time.time())


def submit(household_id: str, fn) -> JSONResponse:
    """Queue `fn(db) -> JSON-able` and answer 202 with the job id."""
    now = time.time()
    with _lock:
        for k in [k for k, j in _jobs.items() if now - j["created"] > TTL]:
            del _jobs[k]
        active = sum(1 for j in _jobs.values() if j["household_id"] == household_id and j["status"] == "running")
        if active >= PER_HOUSEHOLD or len(_jobs) >= MAX_JOBS:
            raise HTTPException(429, "Too many requests are already running, try again in a minute")
        job_id = uuid.uuid4().hex
        _jobs[job_id] = {"household_id": household_id, "status": "running", "result": None, "error": None,
                         "code": None, "created": now, "finished": None}
    _pool.submit(_run, job_id, fn)
    return JSONResponse({"job_id": job_id, "status": "running"}, status_code=202)


def get(household_id: str, job_id: str) -> dict:
    with _lock:
        j = _jobs.get(job_id)
        if not j or j["household_id"] != household_id:
            raise HTTPException(404, "Job not found (the server may have restarted), try again")
        return {"job_id": job_id, "status": j["status"], "result": j["result"], "error": j["error"], "code": j["code"]}


def run(household_id: str, background: bool, db: Session, fn):
    """Background: queue and answer 202. Otherwise run now, turning errors into the usual HTTP answers."""
    if background:
        return submit(household_id, fn)
    try:
        return fn(db)
    except HTTPException:
        raise
    except Exception as e:  # noqa: BLE001
        code, msg = http_error(e)
        if code == 500:
            raise
        raise HTTPException(code, msg) from e
