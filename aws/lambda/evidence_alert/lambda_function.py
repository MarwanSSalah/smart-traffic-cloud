"""BONUS: Lambda + S3 alerting.

Trigger : S3 ObjectCreated on tc-evidence-<account>/evidence/*
Action  : 1. Publishes a custom CloudWatch metric SmartTraffic/EvidenceStored
          2. Sends an SNS alert (email to the Traffic Operator) for
             severe violations (RED_LIGHT), or for every photo if ALERT_ALL=true.
"""
import json
import os
import urllib.parse

import boto3

s3 = boto3.client("s3")
sns = boto3.client("sns")
cw = boto3.client("cloudwatch")

TOPIC = os.environ["OPS_TOPIC_ARN"]
ALERT_ALL = os.getenv("ALERT_ALL", "false").lower() == "true"
SEVERE = {"RED_LIGHT"}


def lambda_handler(event, context):
    alerts = 0
    for rec in event.get("Records", []):
        bucket = rec["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(rec["s3"]["object"]["key"])
        size = rec["s3"]["object"].get("size", 0)
        meta = s3.head_object(Bucket=bucket, Key=key).get("Metadata", {})
        vtype = meta.get("vtype", "UNKNOWN")

        cw.put_metric_data(Namespace="SmartTraffic", MetricData=[
            {"MetricName": "EvidenceStored", "Value": 1, "Unit": "Count",
             "Dimensions": [{"Name": "ViolationType", "Value": vtype}]},
            {"MetricName": "EvidenceBytes", "Value": size, "Unit": "Bytes"},
        ])

        if ALERT_ALL or vtype in SEVERE:
            sns.publish(
                TopicArn=TOPIC,
                Subject=f"[Smart Traffic] {vtype} evidence captured",
                Message=(f"New violation evidence stored.\n\n"
                         f"Violation ID : {meta.get('violation-id', '?')}\n"
                         f"Type         : {vtype}\n"
                         f"Intersection : {meta.get('intersection', '?')}\n"
                         f"Object       : s3://{bucket}/{key} ({size} bytes)\n"
                         f"Retention    : lifecycle policy -> Glacier after 30 days, delete after 365 days"),
            )
            alerts += 1
        print(json.dumps({"event": "evidence_processed", "key": key, "vtype": vtype, "size": size}))
    return {"processed": len(event.get("Records", [])), "alerts_sent": alerts}
