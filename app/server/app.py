"""Smart City Traffic - Violation API (the "Server" mock application).

Runs as a STATELESS container on ECS Fargate behind an ALB.
  - No session state in memory: every request can hit any task.
  - Evidence photos -> S3, violation events -> SQS, tickets -> RDS MySQL.

Local / CI mode (no AWS env vars): SQLite + inline processing.
"""
import base64
import json
import logging
import os
import socket
import sys
import time
import uuid

from flask import Flask, jsonify, redirect, request

import db
import pq
import processing

logging.basicConfig(stream=sys.stdout, level=logging.INFO,
                    format='{"ts":"%(asctime)s","level":"%(levelname)s","logger":"%(name)s","msg":%(message)r}')
log = logging.getLogger("api")

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 3 * 1024 * 1024  # 3 MB max request

REGION = os.getenv("AWS_REGION", "us-east-1")
QUEUE_URL = os.getenv("QUEUE_URL")
EVIDENCE_BUCKET = os.getenv("EVIDENCE_BUCKET")
APP_VERSION = os.getenv("APP_VERSION", "dev")
STARTED = time.time()

_sqs = None


def sqs():
    global _sqs
    if _sqs is None:
        import boto3
        _sqs = boto3.client("sqs", region_name=REGION)
    return _sqs


if not os.getenv("DB_HOST"):
    db.init_sqlite()
    db.reset_conn()  # do not share the start-up connection with forked workers

# Load the ML-KEM key pair once, before gunicorn forks (--preload), so every
# worker process holds the SAME key pair.
pq.load_keys()


@app.before_request
def _start_timer():
    request._t0 = time.time()


@app.after_request
def _access_log(resp):
    try:
        log.info(json.dumps({
            "event": "http", "method": request.method, "path": request.path,
            "status": resp.status_code,
            "ms": round((time.time() - request._t0) * 1000, 1),
            "client_ip": request.headers.get("CF-Connecting-IP") or request.headers.get("X-Forwarded-For", request.remote_addr),
            "cf_ray": request.headers.get("CF-Ray"),
            "task": socket.gethostname(),
        }))
    except Exception:
        pass
    resp.headers["X-Served-By"] = socket.gethostname()
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Cache-Control"] = "no-store"
    return resp


# ---------------------------------------------------------------- health / info
@app.get("/api/health")
def health():
    """ALB health check + smoke test target."""
    db_ok = True
    try:
        db.query("SELECT 1 AS ok")
    except Exception as e:  # report, but keep the container alive
        db_ok = False
        log.error("db health failed: %s", e)
    return jsonify(status="ok" if db_ok else "degraded", db=db_ok, version=APP_VERSION,
                   task=socket.gethostname(), uptime_s=int(time.time() - STARTED),
                   mode="aws" if QUEUE_URL else "local"), (200 if db_ok else 503)


@app.get("/api/config")
def config():
    return jsonify(assets_base_url=os.getenv("ASSETS_BASE_URL", "/assets"),
                   version=APP_VERSION, pq_alg=pq.ALG)


@app.get("/api/whoami")
def whoami():
    """Shows what the origin sees behind Cloudflare (used in Zero-Trust tests)."""
    h = request.headers
    return jsonify(tcp_peer=request.remote_addr, x_forwarded_for=h.get("X-Forwarded-For"),
                   cf_connecting_ip=h.get("CF-Connecting-IP"), cf_ray=h.get("CF-Ray"),
                   cf_ipcountry=h.get("CF-IPCountry"), task=socket.gethostname())


# ---------------------------------------------------------------- dashboard data
@app.get("/api/stats")
def stats():
    return jsonify(db.stats())


@app.get("/api/tickets")
def tickets():
    limit = min(max(int(request.args.get("limit", 50)), 1), 200)
    return jsonify(db.list_tickets(limit))


@app.get("/api/evidence/<vid>")
def evidence(vid):
    v = db.get_violation(vid)
    if not v or not v.get("evidence_key"):
        return jsonify(error="no evidence for this violation"), 404
    if EVIDENCE_BUCKET:
        url = processing.s3_client().generate_presigned_url(
            "get_object", Params={"Bucket": EVIDENCE_BUCKET, "Key": v["evidence_key"]}, ExpiresIn=120)
        return redirect(url, 302)
    return jsonify(error="evidence stored locally", key=v["evidence_key"]), 404


# ---------------------------------------------------------------- ingestion
def _store_evidence(vid, image_b64, payload):
    if not image_b64:
        return None
    raw = base64.b64decode(image_b64, validate=True)
    if len(raw) > 2 * 1024 * 1024:
        raise ValueError("image too large (max 2 MB)")
    key = time.strftime("evidence/%Y/%m/%d/") + f"{vid}.jpg"
    if EVIDENCE_BUCKET:
        meta = {"violation-id": vid,
                "vtype": str(payload.get("type", ""))[:20],
                "intersection": str(payload.get("intersection", ""))[:80].encode("ascii", "ignore").decode()}
        processing.s3_client().put_object(
            Bucket=EVIDENCE_BUCKET, Key=key, Body=raw, ContentType="image/jpeg",
            ServerSideEncryption="AES256", Metadata=meta)
    else:
        os.makedirs("/tmp/evidence", exist_ok=True)
        with open(os.path.join("/tmp/evidence", f"{vid}.jpg"), "wb") as f:
            f.write(raw)
    return key


def _ingest(payload, encrypted=False):
    payload = dict(payload)
    payload["encrypted"] = encrypted
    payload.setdefault("id", "V-" + uuid.uuid4().hex[:12].upper())
    try:
        payload["evidence_key"] = _store_evidence(payload["id"], payload.pop("image_b64", None), payload)
    except Exception as e:
        return jsonify(error=f"bad image: {e}"), 400
    v, err = processing.validate(payload)
    if err:
        return jsonify(error=err), 400

    if QUEUE_URL:
        # Loose coupling: API only queues the event; workers process it.
        db.insert_violation(v)
        sqs().send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps(v),
                           MessageAttributes={"vtype": {"DataType": "String", "StringValue": v["type"]}})
        return jsonify(status="queued", violation_id=v["id"], evidence_key=v["evidence_key"],
                       encrypted=encrypted, accepted_by=socket.gethostname()), 202
    ticket = processing.process(v)
    return jsonify(status="processed", violation_id=v["id"], ticket=ticket,
                   encrypted=encrypted, accepted_by=socket.gethostname()), 201


@app.post("/api/violations")
def create_violation():
    return _ingest(request.get_json(silent=True) or {})


# ---------------------------------------------------------------- post-quantum (bonus)
@app.get("/api/pq/public-key")
def pq_public_key():
    return jsonify(alg=pq.ALG, kem="ML-KEM-768 (FIPS 203)", public_key=pq.public_key_b64())


@app.post("/api/pq/violations")
def pq_violation():
    env = request.get_json(silent=True) or {}
    try:
        t0 = time.time()
        payload = pq.decrypt(env)
        ms = round((time.time() - t0) * 1000, 2)
    except Exception as e:
        log.warning("pq decrypt failed: %s", e)
        return jsonify(error="decryption failed (wrong key or tampered ciphertext)"), 400
    log.info(json.dumps({"event": "pq_decrypted", "alg": pq.ALG, "decrypt_ms": ms}))
    resp, code = _ingest(payload, encrypted=True)
    body = resp.get_json()
    body["pq"] = {"alg": pq.ALG, "decrypt_ms": ms}
    return jsonify(body), code


# ---------------------------------------------------------------- Cloudflare test targets
@app.post("/api/login")
def login():
    """Always 401. Target for the Cloudflare rate-limiting test."""
    return jsonify(error="invalid credentials"), 401


@app.get("/api/search")
def search():
    """Echo endpoint used to test WAF rules (SQLi / XSS). Output is JSON, never HTML."""
    return jsonify(query=request.args.get("q", "")[:200], results=[])


@app.errorhandler(413)
def too_large(_):
    return jsonify(error="payload too large"), 413


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.getenv("PORT", "8000")))
