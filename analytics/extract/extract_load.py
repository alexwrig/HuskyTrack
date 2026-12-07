"""Extract + load: app DB (encrypted) -> analytics DB schema `raw_huskytrack` (decrypted).

This is the "EL" in ELT. The app encrypts spending fields in application code
(AES-256-GCM, see src/lib/crypto.ts), so Postgres -- and therefore dbt -- can't
read them. This script is the only place that holds the key: it reads the app
tables as the read-only `hk_extract` role, decrypts only the fields analytics
needs, and lands them as-is (still text, no business logic) for dbt to model.

Every run is a full refresh inside ONE transaction: tables are truncated and
reloaded, so dbt never sees a half-loaded state, and rows deleted in the app
(e.g. a pending charge that posted) disappear here too. The dataset is a few
thousand rows, so incremental loading would add complexity for no benefit.

Env: APP_DB_READER_URL, ANALYTICS_LOADER_URL, PLAID_ENCRYPTION_KEY
"""

from __future__ import annotations

import base64
import json
import os
import re
from collections.abc import Callable
from datetime import datetime, timezone

import psycopg
from psycopg.rows import dict_row
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

RAW_SCHEMA = "raw_huskytrack"
CIPHERTEXT = re.compile(r"^[0-9a-f]{24}:[0-9a-f]{32}:[0-9a-f]*$")


class Decryptor:
    """Mirror of decrypt()/decryptMaybe() in src/lib/crypto.ts.
    Stored format: iv:authTag:ciphertext, each hex-encoded."""

    def __init__(self, key_b64: str) -> None:
        key = base64.b64decode(key_b64)
        if len(key) != 32:
            raise ValueError("PLAID_ENCRYPTION_KEY must decode to exactly 32 bytes")
        self._aes = AESGCM(key)

    def __call__(self, stored: object) -> str | None:
        """Decrypt ciphertext; pass legacy plaintext (pre-encryption rows) through."""
        if stored is None:
            return None
        s = str(stored)
        if not CIPHERTEXT.match(s):
            return s
        iv, tag, ct = (bytes.fromhex(p) for p in s.split(":"))
        # cryptography expects ciphertext || tag; Node stores the tag separately.
        return self._aes.decrypt(iv, ct + tag, None).decode("utf-8")


# Each table: the SELECT against the app DB, the landed columns (all nullable
# text/plain types -- typing is staging's job), and a row transform.
Row = dict[str, object]


def plaid_transaction_row(r: Row, d: Decryptor) -> tuple:
    # plaid_details is the encrypted JSON of raw Plaid fields; keep only the
    # handful analytics uses (no raw description, address, counterparties).
    details = json.loads(d(r["plaid_details"])) if r["plaid_details"] else {}
    return (
        r["id"], r["plaid_transaction_id"], r["account_id"],
        d(r["date"]), d(r["amount"]), d(r["merchant"]), d(r["category"]),
        r["category_confidence"], r["category_source"], r["is_qualified"], r["pending"], r["merchant_edited"],
        d(r["plaid_category"]),
        details.get("category_detailed"), details.get("category_confidence"),
        details.get("pending_transaction_id"), details.get("authorized_date"),
        details.get("payment_channel"), details.get("iso_currency_code"),
        d(r["city"]), d(r["state"]),
        r["created_at"], r["updated_at"],
    )


TABLES: dict[str, dict] = {
    "plaid_transactions": {
        "select": """SELECT id, plaid_transaction_id, account_id, date, amount, merchant, category,
                            category_confidence, category_source, is_qualified, pending, merchant_edited,
                            plaid_category, plaid_details, city, state, created_at, updated_at
                     FROM plaid_transactions""",
        "columns": """
            id text, plaid_transaction_id text, account_id text,
            date text, amount text, merchant text, category text,
            category_confidence double precision, category_source text,
            is_qualified boolean, pending boolean, merchant_edited boolean,
            plaid_category_primary text, plaid_category_detailed text, plaid_category_confidence text,
            pending_transaction_id text, authorized_date text, payment_channel text, iso_currency_code text,
            city text, state text,
            created_at timestamptz, updated_at timestamptz""",
        "transform": plaid_transaction_row,
    },
    "plaid_accounts": {
        "select": "SELECT id, item_id, account_id, type, subtype, created_at FROM plaid_accounts",
        "columns": "id text, item_id text, account_id text, type text, subtype text, created_at timestamptz",
        "transform": lambda r, d: (r["id"], r["item_id"], r["account_id"], r["type"], r["subtype"], r["created_at"]),
    },
    "plaid_items": {
        "select": "SELECT id, institution_name, status, error_code, last_synced_at, created_at FROM plaid_items",
        "columns": "id text, institution_name text, status text, error_code text, last_synced_at timestamptz, created_at timestamptz",
        "transform": lambda r, d: (r["id"], d(r["institution_name"]), r["status"], r["error_code"], r["last_synced_at"], r["created_at"]),
    },
    "receipts": {
        "select": "SELECT id, date, merchant, amount, category, city, state, is_qualified, created_at FROM receipts",
        "columns": "id text, date text, merchant text, amount text, category text, city text, state text, is_qualified boolean, created_at timestamptz",
        "transform": lambda r, d: (
            r["id"], d(r["date"]), d(r["merchant"]), d(r["amount"]), d(r["category"]),
            d(r["city"]), d(r["state"]), r["is_qualified"], r["created_at"],
        ),
    },
    # Only receipt-creation events are needed: they record how each receipt
    # was ingested and the category it had at creation (to detect manual edits).
    "activity_log": {
        "select": "SELECT id, receipt_id, source, category, created_at FROM activity_log WHERE source <> 'Bank Sync'",
        "columns": "id text, receipt_id text, source text, category text, created_at timestamptz",
        "transform": lambda r, d: (r["id"], r["receipt_id"], r["source"], d(r["category"]), r["created_at"]),
    },
}


def extract(app_url: str, decrypt: Decryptor) -> dict[str, list[tuple]]:
    out: dict[str, list[tuple]] = {}
    with psycopg.connect(app_url, row_factory=dict_row) as conn:
        # One REPEATABLE READ snapshot so all tables are mutually consistent.
        conn.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        with conn.transaction():
            for name, spec in TABLES.items():
                transform: Callable = spec["transform"]
                out[name] = [transform(r, decrypt) for r in conn.execute(spec["select"])]
    return out


def load(loader_url: str, data: dict[str, list[tuple]]) -> None:
    loaded_at = datetime.now(timezone.utc)
    with psycopg.connect(loader_url) as conn, conn.transaction():
        conn.execute(f"CREATE SCHEMA IF NOT EXISTS {RAW_SCHEMA}")
        conn.execute(f"GRANT USAGE ON SCHEMA {RAW_SCHEMA} TO hk_dbt")
        for name, rows in data.items():
            table = f"{RAW_SCHEMA}.{name}"
            # TRUNCATE, not DROP: dbt's staging views depend on these tables.
            # (Changing a column list here means dropping the table by hand once.)
            conn.execute(f"CREATE TABLE IF NOT EXISTS {table} ({TABLES[name]['columns']}, _loaded_at timestamptz NOT NULL)")
            conn.execute(f"TRUNCATE {table}")
            with conn.cursor().copy(f"COPY {table} FROM STDIN") as copy:
                for row in rows:
                    copy.write_row((*row, loaded_at))
            conn.execute(f"GRANT SELECT ON {table} TO hk_dbt")
            print(f"loaded {len(rows):>5} rows -> {table}")


def main() -> None:
    decrypt = Decryptor(os.environ["PLAID_ENCRYPTION_KEY"])
    data = extract(os.environ["APP_DB_READER_URL"], decrypt)
    load(os.environ["ANALYTICS_LOADER_URL"], data)


if __name__ == "__main__":
    main()
