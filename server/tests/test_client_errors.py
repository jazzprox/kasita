"""The app reports its own crashes through the server (the DSN never ships inside the app)."""
import json

import sentry_sdk

from app.routers import client_errors
from tests.test_observability import BEARER, QUERY, reporting  # noqa: F401  (fixture)

URL = "/api/client-errors"
CRASH = {"message": "RangeError (index): Invalid value: Not in inclusive range 0..2: 5", "kind": "flutter",
         "stack": "#0      _ShoppingState.build (package:kasita/screens/shopping.dart:211:9)\n#1      StatefulElement.build (framework.dart:5)",
         "app_version": "0.4.0+44", "platform": "android"}


def test_needs_a_signed_in_session(client, reporting):  # noqa: F811
    assert client.post(URL, json=CRASH).status_code == 401
    sentry_sdk.flush()
    assert reporting.events == []


def test_a_crash_is_forwarded_with_tags_and_a_stable_fingerprint(client, jazz, reporting):  # noqa: F811
    h, _ = jazz
    assert client.post(URL, json=CRASH, headers=h).status_code == 204
    assert client.post(URL, json={**CRASH, "message": "RangeError (index): Invalid value: Not in inclusive range 0..2: 9"},
                       headers=h).status_code == 204
    sentry_sdk.flush()
    first, second = reporting.events
    assert first["message"].startswith("App error: RangeError") and "shopping.dart:211:9" in first["message"]
    assert first["tags"] == {"source": "app", "app_version": "0.4.0+44", "platform": "android", "kind": "flutter"}
    assert first["fingerprint"][0] == "app-error" and first["fingerprint"][2].startswith("#0")
    assert "user" not in first and first["level"] == "error"
    assert second["fingerprint"][2] == first["fingerprint"][2]          # same place in the code: grouped together


def test_secrets_in_the_message_or_stack_are_blanked(client, jazz, reporting):  # noqa: F811
    h, _ = jazz
    body = {**CRASH, "message": f"Failed GET https://kasita.test/api/x?token={QUERY} with Bearer {BEARER}",
            "stack": f"#0 f (package:kasita/api.dart:9:1) password=hunter22hunter22"}
    assert client.post(URL, json=body, headers=h).status_code == 204
    sentry_sdk.flush()
    blob = json.dumps(reporting.events)
    for secret in (QUERY, BEARER, "hunter22"):
        assert secret not in blob, secret
    assert "kasita.test/api/x" in blob


def test_an_api_key_cannot_report(client, jazz, reporting):  # noqa: F811
    h, hid = jazz
    key = client.post(f"/api/households/{hid}/api-keys", headers=h, json={"name": "agent"}).json()["key"]
    assert client.post(URL, json=CRASH, headers={"X-API-Key": key}).status_code == 204
    sentry_sdk.flush()
    assert reporting.events == []


def test_one_user_cannot_flood_the_tracker(client, jazz, reporting):  # noqa: F811
    h, _ = jazz
    client_errors._sent.clear()
    codes = {client.post(URL, json={**CRASH, "message": f"boom {i}"}, headers=h).status_code for i in range(25)}
    sentry_sdk.flush()
    assert codes == {204}                                                # the app never sees a failure
    assert len(reporting.events) == client_errors.PER_USER_PER_HOUR


def test_it_is_quiet_when_reporting_is_off(client, jazz):
    h, _ = jazz
    client_errors._sent.clear()
    assert client.post(URL, json=CRASH, headers=h).status_code == 204


def test_oversized_reports_are_refused(client, jazz):
    h, _ = jazz
    assert client.post(URL, json={**CRASH, "stack": "x" * 50_000}, headers=h).status_code == 422
