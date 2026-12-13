"""payment: simulated payment service provider.

Reads "order created" messages from SQS (long polling), decides, and reports
the result to the orders service. Rules of the simulation:
  - a card ending in 0002 is declined (like the test cards of real providers);
  - an amount above 1000.00 is declined (fraud rule).
A failing message is not deleted: SQS makes it visible again and, after 5
attempts, moves it to the dead-letter queue.

A tiny HTTP server on :8080 answers the liveness probe.
"""
import json
import logging
import os
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import boto3
import httpx

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("payment")

QUEUE_URL = os.environ["QUEUE_URL"]
ORDERS_URL = os.environ.get("ORDERS_URL", "http://orders:8080")
INTERNAL_TOKEN = os.environ["INTERNAL_TOKEN"]
sqs = boto3.client("sqs", region_name=os.environ.get("AWS_REGION", "us-east-1"))


class Health(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802 (http.server API)
        self.send_response(200 if self.path in ("/healthz", "/readyz") else 404)
        self.end_headers()

    def log_message(self, *_):
        pass


def decide(msg: dict) -> tuple[str, str]:
    if msg["card_last4"] == "0002":
        return "REJECTED", "card declined"
    if msg["amount_cents"] > 100000:
        return "REJECTED", "amount above fraud threshold"
    return "PAID", ""


def main() -> None:
    threading.Thread(target=HTTPServer(("0.0.0.0", 8080), Health).serve_forever, daemon=True).start()
    log.info("payment worker started on %s", QUEUE_URL.rsplit("/", 1)[-1])
    with httpx.Client(timeout=5) as http:
        while True:
            resp = sqs.receive_message(QueueUrl=QUEUE_URL, MaxNumberOfMessages=5, WaitTimeSeconds=20)
            for m in resp.get("Messages", []):
                try:
                    body = json.loads(m["Body"])
                    status, reason = decide(body)
                    http.post(
                        f"{ORDERS_URL}/internal/orders/{body['order_id']}/status",
                        json={"status": status, "reason": reason},
                        headers={"X-Internal-Token": INTERNAL_TOKEN},
                    ).raise_for_status()
                    sqs.delete_message(QueueUrl=QUEUE_URL, ReceiptHandle=m["ReceiptHandle"])
                    log.info("order %s: %s %s", body["order_id"], status, reason)
                except Exception:  # noqa: BLE001 (keep the worker alive, SQS retries)
                    log.exception("message %s failed, it will be retried", m.get("MessageId"))


if __name__ == "__main__":
    main()
