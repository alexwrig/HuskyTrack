"""Publish the aggregate marts for Tableau Public.

Tableau Public can't connect to PostgreSQL, and everything it hosts is
public. The only data source it re-syncs automatically is a Google Sheet,
so this writes the two MONTHLY AGGREGATE marts there, one tab each.
Transaction-level data (fct_transactions: merchants, dates, amounts) is
deliberately never published.

Reads as hk_tableau, which can only SELECT analytics_marts.

  python export/publish_marts.py --csv out/      # local CSVs (no Google needed)
  python export/publish_marts.py --sheet         # update the Google Sheet

Env: DBT_HOST, HK_TABLEAU_PASSWORD; for --sheet also GOOGLE_SHEET_ID and
GOOGLE_SERVICE_ACCOUNT_JSON (the service account's JSON key, as text).
"""

from __future__ import annotations

import argparse
import csv
import json
import os
from datetime import date
from decimal import Decimal
from pathlib import Path

import psycopg

# Tab name -> query. Column names here are what Tableau will show.
EXPORTS = {
    "spend_monthly_by_category": """
        select
            transaction_month   as "Month",
            category_name       as "Category",
            case when is_529_eligible then 'Eligible' else 'Not eligible' end as "529 Eligibility",
            transaction_count   as "Transactions",
            total_amount        as "Spend (USD)"
        from analytics_marts.agg_spend_monthly_by_category
        order by 1, 2
    """,
    "categorization_quality": """
        select
            transaction_month       as "Month",
            transaction_count       as "Transactions",
            auto_count              as "Auto-categorized",
            manual_count            as "Manually categorized",
            unclassified_count      as "Unclassified",
            auto_categorized_share  as "Auto-categorized share",
            rule_count              as "By rule",
            ai_count                as "By AI",
            inherited_count         as "Inherited from pending",
            import_count            as "Receipt import"
        from analytics_marts.agg_categorization_quality
        order by 1
    """,
}


def cell(value: object) -> object:
    """Plain types that CSV and the Sheets API both handle."""
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, Decimal):
        return float(value)
    return value


def fetch() -> dict[str, list[list[object]]]:
    tables = {}
    with psycopg.connect(
        host=os.environ["DBT_HOST"], dbname=os.environ.get("DBT_DBNAME", "analytics"),
        user="hk_tableau", password=os.environ["HK_TABLEAU_PASSWORD"], sslmode="require",
    ) as conn:
        for name, query in EXPORTS.items():
            cur = conn.execute(query)
            header = [c.name for c in cur.description]
            tables[name] = [header] + [[cell(v) for v in row] for row in cur.fetchall()]
    return tables


def write_csv(tables: dict[str, list[list[object]]], out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, rows in tables.items():
        path = out_dir / f"{name}.csv"
        with path.open("w", newline="") as f:
            csv.writer(f).writerows(rows)
        print(f"wrote {len(rows) - 1:>4} rows -> {path}")


def write_sheet(tables: dict[str, list[list[object]]]) -> None:
    import gspread  # only needed for --sheet

    client = gspread.service_account_from_dict(json.loads(os.environ["GOOGLE_SERVICE_ACCOUNT_JSON"]))
    sheet = client.open_by_key(os.environ["GOOGLE_SHEET_ID"])
    existing = {ws.title: ws for ws in sheet.worksheets()}
    for name, rows in tables.items():
        ws = existing.get(name) or sheet.add_worksheet(title=name, rows=len(rows), cols=len(rows[0]))
        ws.clear()
        # USER_ENTERED so Sheets parses ISO dates and numbers as real types.
        ws.update(rows, "A1", value_input_option="USER_ENTERED")
        print(f"wrote {len(rows) - 1:>4} rows -> sheet tab {name}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--csv", type=Path, metavar="DIR", help="write one CSV per table to DIR")
    parser.add_argument("--sheet", action="store_true", help="update the Google Sheet")
    args = parser.parse_args()
    if not args.csv and not args.sheet:
        parser.error("choose --csv DIR and/or --sheet")

    tables = fetch()
    if args.csv:
        write_csv(tables, args.csv)
    if args.sheet:
        write_sheet(tables)


if __name__ == "__main__":
    main()
