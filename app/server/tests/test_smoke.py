"""Smoke tests run by GitHub Actions BEFORE anything is deployed to AWS.
If any test fails, the deploy job does not run."""
import base64
import os
import sys

os.environ.pop("DB_HOST", None)
os.environ.pop("QUEUE_URL", None)
os.environ["SQLITE_PATH"] = "/tmp/traffic_test.db"
if os.path.exists("/tmp/traffic_test.db"):
    os.remove("/tmp/traffic_test.db")

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import pytest  # noqa: E402

import app as app_module  # noqa: E402
import pq  # noqa: E402

REGISTERED = "LDM 1791"   # seeded in schema_sqlite.sql
UNKNOWN = "ZZZ 0000"


@pytest.fixture
def client():
    return app_module.app.test_client()


def test_health(client):
    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.get_json()["status"] == "ok"


def test_registered_plate_gets_ticket(client):
    r = client.post("/api/violations", json={
        "camera_id": "CAM-0001", "intersection": "Tahrir Sq / Qasr El Nil",
        "plate": REGISTERED, "type": "SPEEDING", "speed": 92, "speed_limit": 60})
    assert r.status_code == 201
    t = r.get_json()["ticket"]
    assert t["status"] == "ISSUED" and t["fine_egp"] == 500


def test_unknown_plate_goes_to_review(client):
    r = client.post("/api/violations", json={
        "camera_id": "CAM-0002", "intersection": "Ramses / 26 July",
        "plate": UNKNOWN, "type": "RED_LIGHT"})
    assert r.status_code == 201
    assert r.get_json()["ticket"]["status"] == "MANUAL_REVIEW"


def test_bad_input_rejected(client):
    r = client.post("/api/violations", json={"plate": "", "type": "FLYING"})
    assert r.status_code == 400


def test_evidence_image_saved(client):
    img = base64.b64encode(b"\xff\xd8\xff fake jpeg bytes").decode()
    r = client.post("/api/violations", json={
        "camera_id": "CAM-0003", "intersection": "Abbas Bridge", "plate": REGISTERED,
        "type": "BUS_LANE", "image_b64": img})
    assert r.status_code == 201
    assert r.get_json()["violation_id"]


def test_duplicate_is_idempotent(client):
    body = {"id": "V-DUPLICATE001", "camera_id": "CAM-9", "intersection": "X",
            "plate": REGISTERED, "type": "NO_SEATBELT"}
    client.post("/api/violations", json=body)
    client.post("/api/violations", json=body)
    tickets = [t for t in client.get("/api/tickets?limit=200").get_json()
               if t["violation_id"] == "V-DUPLICATE001"]
    assert len(tickets) == 1


def test_post_quantum_roundtrip(client):
    ek = base64.b64decode(client.get("/api/pq/public-key").get_json()["public_key"])
    env = pq.encrypt_for(ek, {"camera_id": "CAM-PQ", "intersection": "Nasr City",
                              "plate": REGISTERED, "type": "RED_LIGHT"})
    r = client.post("/api/pq/violations", json=env)
    assert r.status_code == 201
    assert r.get_json()["encrypted"] is True


def test_post_quantum_tamper_detected(client):
    ek = base64.b64decode(client.get("/api/pq/public-key").get_json()["public_key"])
    env = pq.encrypt_for(ek, {"camera_id": "C", "intersection": "I", "plate": "A 1", "type": "SPEEDING"})
    ct = bytearray(base64.b64decode(env["ciphertext"]))
    ct[0] ^= 0xFF
    env["ciphertext"] = base64.b64encode(bytes(ct)).decode()
    assert client.post("/api/pq/violations", json=env).status_code == 400


def test_stats(client):
    s = client.get("/api/stats").get_json()
    assert s["vehicles_registered"] == 40
    assert s["tickets"] >= 1
