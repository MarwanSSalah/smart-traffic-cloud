"""Core business logic shared by the API (local mode) and the SQS worker (AWS mode).

Flow for one violation:
  1. Check the plate against the vehicle registry (RDS).
  2. If registered  -> ISSUED ticket with a fine, publish a citation to SNS
                      (SNS sends the SMS/email to the driver).
     If unknown     -> MANUAL_REVIEW ticket (no fine yet).
  3. Idempotent: the same violation_id never creates two tickets
     (SQS is at-least-once delivery, so duplicates can happen).
"""
import json
import logging
import os
import socket
import uuid
from datetime import datetime, timezone

import db

log = logging.getLogger("processing")

_sns = None
_s3 = None


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def worker_id():
    return os.getenv("WORKER_NAME", socket.gethostname())


def sns_client():
    global _sns
    if _sns is None and os.getenv("CITATIONS_TOPIC_ARN"):
        import boto3
        _sns = boto3.client("sns", region_name=os.getenv("AWS_REGION", "us-east-1"))
    return _sns


def s3_client():
    global _s3
    if _s3 is None and os.getenv("EVIDENCE_BUCKET"):
        import boto3
        _s3 = boto3.client("s3", region_name=os.getenv("AWS_REGION", "us-east-1"))
    return _s3


VALID_TYPES = set(db.FINES_EGP)


def validate(payload):
    """Returns (clean_dict, error_message)."""
    if not isinstance(payload, dict):
        return None, "body must be a JSON object"
    plate = str(payload.get("plate", "")).strip().upper()
    vtype = str(payload.get("type", "")).strip().upper()
    camera = str(payload.get("camera_id", "")).strip()
    inter = str(payload.get("intersection", "")).strip()
    if not plate or len(plate) > 16:
        return None, "plate is required (max 16 chars)"
    if vtype not in VALID_TYPES:
        return None, f"type must be one of {sorted(VALID_TYPES)}"
    if not camera or not inter:
        return None, "camera_id and intersection are required"
    clean = {
        "id": payload.get("id") or "V-" + uuid.uuid4().hex[:12].upper(),
        "camera_id": camera[:40],
        "intersection": inter[:80],
        "plate": plate,
        "type": vtype,
        "speed": int(payload["speed"]) if payload.get("speed") is not None else None,
        "speed_limit": int(payload["speed_limit"]) if payload.get("speed_limit") is not None else None,
        "received_at": now_iso(),
        "encrypted": bool(payload.get("encrypted")),
        "evidence_key": payload.get("evidence_key"),
    }
    return clean, None


def process(v):
    """Turn a validated violation into a ticket. Returns the ticket dict."""
    if db.ticket_exists(v["id"]):
        log.info("duplicate violation %s ignored (idempotent)", v["id"])
        return None
    if not db.get_violation(v["id"]):
        db.insert_violation(v)

    vehicle = db.find_vehicle(v["plate"])
    ticket = {
        "id": "T-" + uuid.uuid4().hex[:10].upper(),
        "violation_id": v["id"],
        "plate": v["plate"],
        "owner_name": vehicle["owner_name"] if vehicle else None,
        "fine_egp": db.FINES_EGP[v["type"]] if vehicle else 0,
        "status": "ISSUED" if vehicle else "MANUAL_REVIEW",
        "issued_at": now_iso(),
        "processed_by": worker_id(),
    }
    db.insert_ticket(ticket)

    if vehicle and sns_client():
        msg = (f"Traffic citation {ticket['id']}: vehicle {v['plate']} ({vehicle['model']}) "
               f"- {v['type'].replace('_', ' ').lower()} at {v['intersection']} on "
               f"{v['received_at']}. Fine: {ticket['fine_egp']} EGP. "
               f"Notify: {vehicle['owner_email']} / {vehicle['owner_phone']}")
        sns_client().publish(
            TopicArn=os.environ["CITATIONS_TOPIC_ARN"],
            Subject=f"Traffic citation {ticket['id']}",
            Message=msg,
            MessageAttributes={"vtype": {"DataType": "String", "StringValue": v["type"]}},
        )
    log.info(json.dumps({"event": "ticket_created", **ticket}))
    return ticket
