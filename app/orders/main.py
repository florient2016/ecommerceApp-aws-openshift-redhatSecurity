"""orders: turns a cart into an order and asks for the payment.

PCI-DSS in one rule: the card number (PAN) never leaves this process. It is
checked (Luhn), reduced to its last 4 digits and to an HMAC fingerprint, and
then forgotten. It is never stored, never logged and never sent to SQS.

AWS access (SQS) uses the IAM role of the Kubernetes service account "orders"
(STS web identity): there is no AWS key anywhere in the pod.
"""
import hashlib
import hmac
import json
import logging
import os
import uuid
from contextlib import asynccontextmanager

import boto3
import httpx
import psycopg
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("orders")

CATALOG_URL = os.environ.get("CATALOG_URL", "http://catalog:8080")
CART_URL = os.environ.get("CART_URL", "http://cart:8080")
QUEUE_URL = os.environ["QUEUE_URL"]
HMAC_KEY = os.environ["PAYMENT_HMAC_KEY"].encode()
INTERNAL_TOKEN = os.environ["INTERNAL_TOKEN"]

sqs = boto3.client("sqs", region_name=os.environ.get("AWS_REGION", "us-east-1"))


def conninfo() -> str:
    return (
        f"host={os.environ['DB_HOST']} port={os.environ.get('DB_PORT', '5432')} "
        f"dbname={os.environ['DB_NAME']} user={os.environ['DB_USER']} "
        f"password={os.environ['DB_PASSWORD']} sslmode={os.environ.get('DB_SSLMODE', 'require')} "
        "connect_timeout=5"
    )


@asynccontextmanager
async def lifespan(_: FastAPI):
    with psycopg.connect(conninfo()) as conn:
        conn.execute(
            """CREATE TABLE IF NOT EXISTS orders (
                   id UUID PRIMARY KEY,
                   session TEXT NOT NULL,
                   amount_cents INTEGER NOT NULL,
                   items JSONB NOT NULL,
                   card_last4 CHAR(4) NOT NULL,
                   status TEXT NOT NULL DEFAULT 'PENDING_PAYMENT',
                   created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
                   updated_at TIMESTAMPTZ NOT NULL DEFAULT now())"""
        )
    yield


app = FastAPI(title="nimba-orders", lifespan=lifespan)


class Card(BaseModel):
    number: str = Field(min_length=12, max_length=19, pattern=r"^\d+$")
    expiry: str = Field(pattern=r"^(0[1-9]|1[0-2])/\d{2}$")


class Checkout(BaseModel):
    session: str = Field(pattern=r"^[A-Za-z0-9]{1,64}$")
    card: Card


class StatusUpdate(BaseModel):
    status: str = Field(pattern=r"^(PAID|REJECTED)$")
    reason: str = ""


def luhn_ok(number: str) -> bool:
    digits = [int(d) for d in number][::-1]
    total = sum(d if i % 2 == 0 else (d * 2 - 9 if d * 2 > 9 else d * 2) for i, d in enumerate(digits))
    return total % 10 == 0


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz():
    try:
        with psycopg.connect(conninfo()) as conn:
            conn.execute("SELECT 1")
    except psycopg.Error as exc:
        raise HTTPException(503, f"database unavailable: {exc.__class__.__name__}") from exc
    return {"status": "ready"}


@app.post("/api/orders", status_code=202)
def checkout(body: Checkout):
    if not luhn_ok(body.card.number):
        raise HTTPException(400, "invalid card number")
    with httpx.Client(timeout=5) as http:
        cart = http.get(f"{CART_URL}/api/cart/{body.session}").raise_for_status().json()
        if not cart["items"]:
            raise HTTPException(400, "empty cart")
        amount = 0
        for item in cart["items"]:
            product = http.get(f"{CATALOG_URL}/api/products/{item['sku']}").raise_for_status().json()
            amount += product["price_cents"] * item["quantity"]

    order_id = uuid.uuid4()
    last4 = body.card.number[-4:]
    fingerprint = hmac.new(HMAC_KEY, body.card.number.encode(), hashlib.sha256).hexdigest()
    with psycopg.connect(conninfo()) as conn:
        conn.execute(
            "INSERT INTO orders (id, session, amount_cents, items, card_last4) VALUES (%s, %s, %s, %s, %s)",
            (order_id, body.session, amount, json.dumps(cart["items"]), last4),
        )
    sqs.send_message(
        QueueUrl=QUEUE_URL,
        MessageBody=json.dumps(
            {"order_id": str(order_id), "amount_cents": amount, "card_last4": last4, "card_fingerprint": fingerprint}
        ),
    )
    with httpx.Client(timeout=5) as http:
        http.delete(f"{CART_URL}/api/cart/{body.session}")
    log.info("order %s created, amount %d cents, card ****%s", order_id, amount, last4)
    return {"order_id": str(order_id), "amount_cents": amount, "status": "PENDING_PAYMENT"}


@app.get("/api/orders/{order_id}")
def get_order(order_id: uuid.UUID):
    with psycopg.connect(conninfo()) as conn:
        r = conn.execute(
            "SELECT id, amount_cents, items, card_last4, status, created_at FROM orders WHERE id = %s", (order_id,)
        ).fetchone()
    if r is None:
        raise HTTPException(404, "unknown order")
    return {"order_id": str(r[0]), "amount_cents": r[1], "items": r[2], "card": f"****{r[3]}",
            "status": r[4], "created_at": r[5].isoformat()}


# Called by the payment worker only. The frontend does not proxy /internal, and a
# NetworkPolicy lets only the payment pods reach this service: two independent
# barriers, plus a shared token.
@app.post("/internal/orders/{order_id}/status")
def set_status(order_id: uuid.UUID, update: StatusUpdate, x_internal_token: str = Header("")):
    if not hmac.compare_digest(x_internal_token, INTERNAL_TOKEN):
        raise HTTPException(403, "forbidden")
    with psycopg.connect(conninfo()) as conn:
        cur = conn.execute(
            "UPDATE orders SET status = %s, updated_at = now() WHERE id = %s AND status = 'PENDING_PAYMENT'",
            (update.status, order_id),
        )
    log.info("order %s -> %s %s", order_id, update.status, update.reason)
    return {"order_id": str(order_id), "updated": cur.rowcount == 1}
