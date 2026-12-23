"""Processing & Ticketing worker (stateless container, scales horizontally).

Long-polls SQS. For each violation event it verifies the plate in RDS,
creates a ticket and publishes the citation to SNS.

Design for failure:
  - A message is deleted ONLY after it is processed. If this task crashes,
    the message becomes visible again after the visibility timeout and
    another worker picks it up.
  - After 3 failed attempts SQS moves the message to the dead-letter queue
    (tc-violations-dlq) for investigation.
  - Processing is idempotent (one ticket per violation_id).
"""
import json
import logging
import os
import signal
import sys
import time

import boto3

import db
import processing

logging.basicConfig(stream=sys.stdout, level=logging.INFO,
                    format='{"ts":"%(asctime)s","level":"%(levelname)s","logger":"%(name)s","msg":%(message)r}')
log = logging.getLogger("worker")

QUEUE_URL = os.environ["QUEUE_URL"]
REGION = os.getenv("AWS_REGION", "us-east-1")
running = True


def stop(*_):
    global running
    log.info("SIGTERM received - finishing current batch then exiting")
    running = False


signal.signal(signal.SIGTERM, stop)


def main():
    sqs = boto3.client("sqs", region_name=REGION)
    log.info("worker %s started, queue=%s", processing.worker_id(), QUEUE_URL)
    while running:
        try:
            resp = sqs.receive_message(QueueUrl=QUEUE_URL, MaxNumberOfMessages=10,
                                       WaitTimeSeconds=20, MessageAttributeNames=["All"])
        except Exception as e:
            log.error("receive failed: %s", e)
            time.sleep(5)
            continue
        for m in resp.get("Messages", []):
            try:
                v = json.loads(m["Body"])
                processing.process(v)
                sqs.delete_message(QueueUrl=QUEUE_URL, ReceiptHandle=m["ReceiptHandle"])
            except Exception as e:
                # Do NOT delete: SQS will retry, then send to the DLQ.
                log.error("processing failed for message %s: %s", m.get("MessageId"), e)
                db.reset_conn()
    log.info("worker stopped cleanly")


if __name__ == "__main__":
    main()
