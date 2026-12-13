"""cart: one shopping cart per browser session, stored in ElastiCache Redis.

Redis is reached over TLS (rediss://) with an AUTH token. Keys are prefixed by
the environment, because dev, uat and prod share one small Redis node to keep
the lab cheap (in a real production, prod gets its own cluster).
"""
import os

import redis
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field

PREFIX = os.environ.get("KEY_PREFIX", "dev")
TTL_SECONDS = 7 * 24 * 3600

pool = redis.ConnectionPool(
    host=os.environ["REDIS_HOST"],
    port=int(os.environ.get("REDIS_PORT", "6379")),
    password=os.environ.get("REDIS_PASSWORD") or None,
    connection_class=redis.SSLConnection if os.environ.get("REDIS_TLS", "true") == "true" else redis.Connection,
    socket_timeout=3,
    decode_responses=True,
)

app = FastAPI(title="nimba-cart")


class Item(BaseModel):
    sku: str = Field(pattern=r"^[A-Z]{2}-\d{3}$")
    quantity: int = Field(ge=1, le=20)


def key(session: str) -> str:
    if not session.isalnum() or len(session) > 64:
        raise HTTPException(400, "invalid session id")
    return f"{PREFIX}:cart:{session}"


def client() -> redis.Redis:
    return redis.Redis(connection_pool=pool)


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz():
    try:
        client().ping()
    except redis.RedisError as exc:
        raise HTTPException(503, f"redis unavailable: {exc.__class__.__name__}") from exc
    return {"status": "ready"}


@app.get("/api/cart/{session}")
def get_cart(session: str):
    items = client().hgetall(key(session))
    return {"session": session, "items": [{"sku": s, "quantity": int(q)} for s, q in sorted(items.items())]}


@app.post("/api/cart/{session}/items")
def add_item(session: str, item: Item):
    k = key(session)
    r = client()
    r.hincrby(k, item.sku, item.quantity)
    r.expire(k, TTL_SECONDS)
    return get_cart(session)


@app.delete("/api/cart/{session}")
def clear_cart(session: str):
    client().delete(key(session))
    return {"session": session, "items": []}
