"""catalog: product list of Nimba Shop, stored in PostgreSQL (RDS).

Credentials come from environment variables filled by a Kubernetes Secret.
In the naive version that Secret is written by hand; from module 3 on it is
created by External Secrets Operator from AWS Secrets Manager. The code is the
same: the application never knows where its secret comes from.
"""
import os
from contextlib import asynccontextmanager

import psycopg
from fastapi import FastAPI, HTTPException

SEED = [
    ("NB-001", "Wax print tote bag", 2500, 40),
    ("NB-002", "Ceramic coffee cup", 1200, 120),
    ("NB-003", "Handwoven basket", 3900, 15),
    ("NB-004", "Shea butter soap (set of 3)", 900, 200),
    ("NB-005", "Linen apron", 2800, 30),
]


def conninfo() -> str:
    return (
        f"host={os.environ['DB_HOST']} port={os.environ.get('DB_PORT', '5432')} "
        f"dbname={os.environ['DB_NAME']} user={os.environ['DB_USER']} "
        f"password={os.environ['DB_PASSWORD']} sslmode={os.environ.get('DB_SSLMODE', 'require')} "
        "connect_timeout=5"
    )


def init_db() -> None:
    with psycopg.connect(conninfo()) as conn:
        conn.execute(
            """CREATE TABLE IF NOT EXISTS products (
                   sku TEXT PRIMARY KEY,
                   name TEXT NOT NULL,
                   price_cents INTEGER NOT NULL CHECK (price_cents > 0),
                   stock INTEGER NOT NULL DEFAULT 0)"""
        )
        for row in SEED:
            conn.execute(
                "INSERT INTO products (sku, name, price_cents, stock) VALUES (%s, %s, %s, %s) "
                "ON CONFLICT (sku) DO NOTHING",
                row,
            )


@asynccontextmanager
async def lifespan(_: FastAPI):
    init_db()
    yield


app = FastAPI(title="nimba-catalog", lifespan=lifespan)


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


@app.get("/api/products")
def list_products():
    with psycopg.connect(conninfo()) as conn:
        rows = conn.execute("SELECT sku, name, price_cents, stock FROM products ORDER BY sku").fetchall()
    return [{"sku": r[0], "name": r[1], "price_cents": r[2], "stock": r[3]} for r in rows]


@app.get("/api/products/{sku}")
def get_product(sku: str):
    with psycopg.connect(conninfo()) as conn:
        r = conn.execute("SELECT sku, name, price_cents, stock FROM products WHERE sku = %s", (sku,)).fetchone()
    if r is None:
        raise HTTPException(404, "unknown product")
    return {"sku": r[0], "name": r[1], "price_cents": r[2], "stock": r[3]}
