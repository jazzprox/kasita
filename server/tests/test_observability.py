"""Error reports go to GlitchTip, and never carry request data, tokens or keys."""
import json

import pytest
import sentry_sdk
from fastapi import HTTPException
from fastapi.testclient import TestClient
from sentry_sdk.transport import Transport

from app import observability as obs
from app.main import app


# Built at run time: the SDK also sends a few lines of SOURCE CODE around a crash, so a secret written out in this
# file would show up in the report for the wrong reason. In production those lines are Kasita's code, not request data.
BEARER = "abcdef" + "0123456789abcdef"
APIKEY = "SUPER" + "SECRET"
QUERY = "QUERY" + "SECRET"


class Capture(Transport):
    """Collects what the SDK would have sent to GlitchTip."""

    def __init__(self, options=None):
        super().__init__(options)
        self.events = []

    def capture_envelope(self, envelope):
        event = envelope.get_event()
        if event is not None:
            self.events.append(event)


@pytest.fixture
def reporting():
    sink = Capture()
    assert obs.init_error_reporting("https://abc123@glitch.example/9", transport=sink) is True
    try:
        yield sink
    finally:
        sentry_sdk.get_global_scope().set_client(None)


@pytest.fixture
def boom_routes():
    def crash():
        raise RuntimeError(f"failed with Bearer {BEARER} and apikey={APIKEY} at https://x.test/p?token={QUERY}")

    def upstream():
        raise HTTPException(502, "the AI service is down")

    def missing():
        raise HTTPException(404, "no such product")

    before = list(app.router.routes)
    app.add_api_route("/__boom", crash, methods=["POST"])
    app.add_api_route("/__upstream", upstream, methods=["GET"])
    app.add_api_route("/__missing", missing, methods=["GET"])
    added = app.router.routes[len(before):]
    app.router.routes[:] = added + before      # in front of the catch-all that serves the web app
    # Starlette builds its middleware stack on the first request, and Sentry hooks in at that moment. Earlier tests
    # already built it, so build it again after init (in production Sentry starts at import, before any request).
    app.middleware_stack = None
    try:
        yield TestClient(app, raise_server_exceptions=False)
    finally:
        app.router.routes[:] = before
        app.middleware_stack = None


def test_nothing_is_started_without_a_dsn():
    assert obs.init_error_reporting("") is False
    assert obs.init_error_reporting(None) is False


def test_redact_blanks_secrets_but_keeps_the_story():
    out = obs.redact("GET https://api.upcdatabase.org/product/123?apikey=ABC123 failed: Bearer eyJhbGciOi.payload.sig token=zzz999")
    for secret in ("ABC123", "eyJhbGciOi", "zzz999"):
        assert secret not in out
    assert "api.upcdatabase.org/product/123" in out and "failed" in out
    assert obs.redact("a 64 bit hex " + "f" * 64) == "a 64 bit hex [redacted]"
    assert obs.redact("Milk 1 l not found") == "Milk 1 l not found"
    assert obs.redact(None) is None


def test_scrub_removes_everything_but_the_exception_and_the_route():
    event = {
        "request": {"url": "https://kasita/api/x?token=Q", "method": "POST", "headers": {"Authorization": "Bearer t"},
                    "cookies": {"s": "c"}, "data": {"receipt": "milk"}, "query_string": "token=Q", "env": {"A": "b"}},
        "user": {"id": "u"}, "breadcrumbs": {"values": [1]}, "extra": {"k": "v"}, "modules": {"a": "1"},
        "exception": {"values": [{"type": "ValueError", "value": "boom key=SECRET",
                                  "stacktrace": {"frames": [{"function": "f", "vars": {"token": "t"}}]}}]},
        "transaction": "/api/x",
    }
    out = obs.scrub(event)
    assert out["request"] == {"url": "https://kasita/api/x", "method": "POST"}
    for gone in ("user", "breadcrumbs", "extra", "modules"):
        assert gone not in out
    exc = out["exception"]["values"][0]
    assert exc["type"] == "ValueError" and "SECRET" not in exc["value"] and "vars" not in exc["stacktrace"]["frames"][0]
    assert out["transaction"] == "/api/x"


def test_a_crashing_request_is_reported_without_leaking_anything(reporting, boom_routes):
    r = boom_routes.post("/__boom?token=QUERYSECRET", json={"note": "RECEIPT-CONTENT milk 4.50"},
                         headers={"Authorization": "Bearer SECRETTOKEN123456", "Cookie": "session=COOKIEVALUE"})
    assert r.status_code == 500
    sentry_sdk.flush()
    assert len(reporting.events) == 1
    blob = json.dumps(reporting.events[0])
    for secret in ("SECRETTOKEN123456", "QUERYSECRET", "RECEIPT-CONTENT", "SUPERSECRET", "abcdef0123456789abcdef", "COOKIEVALUE"):
        assert secret not in blob, secret
    assert "RuntimeError" in blob and "/__boom" in blob


def test_server_side_failures_are_reported_but_client_mistakes_are_not(reporting, boom_routes):
    assert boom_routes.get("/__upstream").status_code == 502
    assert boom_routes.get("/__missing").status_code == 404
    assert boom_routes.get("/api/households").status_code in (401, 403)   # not signed in
    sentry_sdk.flush()
    assert len(reporting.events) == 1
    assert "the AI service is down" in json.dumps(reporting.events[0])


def test_email_addresses_are_blanked():
    assert obs.redact("no account for someone.else+x@example.co.uk here") == "no account for [email] here"
