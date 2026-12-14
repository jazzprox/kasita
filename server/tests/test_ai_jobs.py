import io
import threading
import time

from PIL import Image

from app.services import codex, cook, identify as ident, jobs, mealplan


def photo():
    buf = io.BytesIO()
    Image.new("RGB", (300, 300), "orange").save(buf, "JPEG")
    return buf.getvalue()


def wait(client, h, hid, resp, secs=10):
    assert resp.status_code == 202, resp.text
    jid = resp.json()["job_id"]
    end = time.time() + secs
    while time.time() < end:
        j = client.get(f"/api/households/{hid}/jobs/{jid}", headers=h).json()
        if j["status"] != "running":
            return j
        time.sleep(0.05)
    raise AssertionError("job never finished")


def test_cook_in_background_matches_the_plain_answer(client, jazz, monkeypatch):
    h, hid = jazz
    monkeypatch.setattr(cook, "pantry", lambda db, hh: ["Rice (2 kg)"])
    monkeypatch.setattr(cook, "ask_chatgpt", lambda db, hh, prompt: {"ideas": [{"title": "Rice bowl", "minutes": 10, "uses": ["Rice"]}]})
    plain = client.post(f"/api/households/{hid}/cook", json={}, headers=h)
    assert plain.status_code == 200
    r = client.post(f"/api/households/{hid}/cook?background=true", json={}, headers=h)
    assert r.status_code == 202
    j = wait(client, h, hid, r)
    assert j["status"] == "done" and j["result"] == plain.json() and j["error"] is None


def test_photo_jobs_return_result_and_errors_with_the_status_the_plain_call_uses(client, jazz, monkeypatch):
    h, hid = jazz
    monkeypatch.setattr(ident, "ask_chatgpt", lambda db, hh, jpeg: {"name": "Roland rice vinegar 500 ml", "category": "Pantry"})
    r = client.post(f"/api/households/{hid}/products/identify?background=true", headers=h,
                    files={"file": ("p.jpg", photo(), "image/jpeg")})
    j = wait(client, h, hid, r)
    assert j["status"] == "done" and j["result"]["name"].startswith("Roland")

    def boom(db, hh, jpeg):
        raise codex.CodexError("ChatGPT is not connected")
    monkeypatch.setattr(ident, "ask_chatgpt", boom)
    r = client.post(f"/api/households/{hid}/products/identify?background=true", headers=h,
                    files={"file": ("p.jpg", photo(), "image/jpeg")})
    j = wait(client, h, hid, r)
    assert (j["status"], j["code"], j["error"]) == ("failed", 502, "ChatGPT is not connected")
    plain = client.post(f"/api/households/{hid}/products/identify", headers=h, files={"file": ("p.jpg", photo(), "image/jpeg")})
    assert plain.status_code == 502


def test_plan_suggest_failure_in_background(client, jazz, monkeypatch):
    h, hid = jazz
    def boom(*a, **k):
        raise codex.CodexError("ChatGPT took too long")
    monkeypatch.setattr(mealplan, "ask_chatgpt", boom)
    j = wait(client, h, hid, client.post(f"/api/households/{hid}/plan/suggest?background=true", headers=h, json={"days": 2}))
    assert (j["status"], j["code"], j["error"]) == ("failed", 502, "ChatGPT took too long")


def test_a_slow_job_does_not_block_other_requests(client, jazz, monkeypatch):
    h, hid = jazz
    gate = threading.Event()
    monkeypatch.setattr(ident, "ask_chatgpt", lambda db, hh, jpeg: gate.wait(10) and {"name": "Slow thing"})
    r = client.post(f"/api/households/{hid}/products/identify?background=true", headers=h,
                    files={"file": ("p.jpg", photo(), "image/jpeg")})
    assert r.status_code == 202
    t = time.time()
    assert client.get("/api/health").status_code == 200
    assert client.get(f"/api/households/{hid}/jobs/{r.json()['job_id']}", headers=h).json()["status"] == "running"
    assert time.time() - t < 2
    gate.set()
    assert wait(client, h, hid, r)["status"] == "done"


def test_jobs_belong_to_their_household_and_need_login(client, jazz, monkeypatch):
    from tests.conftest import login, make_user
    h, hid = jazz
    monkeypatch.setattr(cook, "pantry", lambda db, hh: ["Rice (2 kg)"])
    monkeypatch.setattr(cook, "ask_chatgpt", lambda db, hh, prompt: {"ideas": []})
    jid = client.post(f"/api/households/{hid}/cook?background=true", json={}, headers=h).json()["job_id"]
    assert client.get(f"/api/households/{hid}/jobs/{jid}").status_code == 401
    other = login(client, *make_user("other@example.com", "other-password-123", "Other"))
    oh = client.post("/api/households", json={"name": "Other"}, headers=other).json()["id"]
    assert client.get(f"/api/households/{oh}/jobs/{jid}", headers=other).status_code == 404
    assert client.get(f"/api/households/{hid}/jobs/{jid}", headers=other).status_code == 404
    assert client.get(f"/api/households/{hid}/jobs/nope", headers=h).status_code == 404


def test_a_household_cannot_pile_up_jobs(client, jazz, monkeypatch):
    h, hid = jazz
    gate = threading.Event()
    monkeypatch.setattr(cook, "pantry", lambda db, hh: ["Rice (2 kg)"])
    monkeypatch.setattr(cook, "ask_chatgpt", lambda db, hh, prompt: gate.wait(10) and {"ideas": []})
    codes = [client.post(f"/api/households/{hid}/cook?background=true", json={}, headers=h).status_code for _ in range(6)]
    gate.set()
    assert codes[:jobs.PER_HOUSEHOLD] == [202] * jobs.PER_HOUSEHOLD and codes[jobs.PER_HOUSEHOLD:] == [429, 429]


def test_old_jobs_expire(client, jazz, monkeypatch):
    h, hid = jazz
    monkeypatch.setattr(cook, "pantry", lambda db, hh: ["Rice (2 kg)"])
    monkeypatch.setattr(cook, "ask_chatgpt", lambda db, hh, prompt: {"ideas": []})
    r = client.post(f"/api/households/{hid}/cook?background=true", json={}, headers=h)
    wait(client, h, hid, r)
    jobs._jobs[r.json()["job_id"]]["created"] -= jobs.TTL + 1
    client.post(f"/api/households/{hid}/cook?background=true", json={}, headers=h)
    assert client.get(f"/api/households/{hid}/jobs/{r.json()['job_id']}", headers=h).status_code == 404
