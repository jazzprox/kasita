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
_REQUEST_PARTS = ("data", "cookies", "headers", "query_string", "env")


def redact(text):
    """Blank out anything in a message that could be a secret. Non-strings are returned as they are."""
    if not isinstance(text, str):
        return text
    text = _URL_QUERY.sub(r"\1?[redacted]", text)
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
