"""Error reporting to the household's own GlitchTip (Sentry-compatible). Off unless KASITA_SENTRY_DSN is set.

Kasita handles receipts, bills, login tokens and API keys, so nothing about a request is sent: no body, headers, cookies,
query string, user, local variables or breadcrumbs. An event carries the exception type, its message (with anything that
looks like a secret blanked out), the stack and the route. Only 5xx responses and unhandled exceptions are reported:
a wrong password or a missing product is not an error worth a notification.
"""
import re

_BEARER = re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+")
# key=value / "key": value for names that usually hold a secret (the upcdatabase key travels in the URL)
_NAMED = re.compile(r"(?i)((?:api[_-]?key|apikey|key|token|secret|password|passwd|authorization|auth|signature)[\"']?\s*[=:]\s*[\"']?)[^\s\"'&,;)]+")
_URL_QUERY = re.compile(r"(https?://[^\s\"'?#]+)\?[^\s\"'#]*")
_LONG_TOKEN = re.compile(r"\b[A-Za-z0-9_-]{40,}\b")
_EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
_REQUEST_PARTS = ("data", "cookies", "headers", "query_string", "env")


def redact(text):
    """Blank out anything in a message that could be a secret. Non-strings are returned as they are."""
    if not isinstance(text, str):
        return text
    text = _URL_QUERY.sub(r"\1?[redacted]", text)
    text = _EMAIL.sub("[email]", text)
    text = _BEARER.sub(r"\1[redacted]", text)
    text = _NAMED.sub(r"\1[redacted]", text)
    return _LONG_TOKEN.sub("[redacted]", text)


def scrub(event, hint=None):
    """sentry_sdk before_send: strip everything that is not the exception, its stack and the route."""
    req = event.get("request")
    if isinstance(req, dict):
        for part in _REQUEST_PARTS:
            req.pop(part, None)
        if isinstance(req.get("url"), str):
            req["url"] = req["url"].split("?", 1)[0]
    for key in ("user", "breadcrumbs", "extra", "modules"):
        event.pop(key, None)
    if isinstance(event.get("message"), str):
        event["message"] = redact(event["message"])
    entry = event.get("logentry")
    if isinstance(entry, dict):
        for k in ("message", "formatted"):
            entry[k] = redact(entry.get(k))
        entry.pop("params", None)
    for exc in (event.get("exception") or {}).get("values") or []:
        exc["value"] = redact(exc.get("value"))
        for frame in (exc.get("stacktrace") or {}).get("frames") or []:
            frame.pop("vars", None)
    return event


def init_error_reporting(dsn, environment="production", transport=None):
    """Start reporting when a DSN is configured. Returns whether it started. `transport` is for tests."""
    if not dsn:
        return False
    import sentry_sdk

    sentry_sdk.init(
        dsn=dsn,
        environment=environment,
        send_default_pii=False,
        include_local_variables=False,
        max_request_body_size="never",
        max_breadcrumbs=0,
        traces_sample_rate=0.0,
        before_send=scrub,
        transport=transport,
    )
    return True


MAX_MESSAGE, MAX_STACK = 500, 6000
_FRAME = re.compile(r"\S+\.dart(?:\.js)?:\d+(?::\d+)?|#\d+\s+.+")


def client_error_event(message: str, stack: str, kind: str, app_version: str, platform: str) -> dict:
    """A GlitchTip event for an error the APP caught (the app never holds the DSN: it asks the server to report).
    The text is capped and redacted like every other event; grouped by the message's first line plus the top stack
    frame, so one crash loop is one issue, not hundreds."""
    first = redact(message.strip().splitlines()[0] if message.strip() else "unknown error")[:160]
    top = next(iter(_FRAME.findall(stack or "")), "")[:160]
    body = redact(message.strip())[:MAX_MESSAGE]
    if stack:
        body += "\n\n" + redact(stack)[:MAX_STACK]
    return {"level": "error", "logger": "kasita.app", "message": f"App error: {body}",
            "fingerprint": ["app-error", first, redact(top)],
            "tags": {"source": "app", "app_version": app_version[:40], "platform": platform[:20], "kind": kind[:20]}}


def report_client_error(event: dict) -> bool:
    """Send the event when reporting is on. False when it is off (nothing configured)."""
    import sentry_sdk
    if not sentry_sdk.is_initialized():
        return False
    sentry_sdk.capture_event(event)
    return True
