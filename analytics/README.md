# HuskyTrack analytics (dbt)

A tested analytics layer between HuskyTrack's raw data (Plaid bank
transactions and app receipts) and Tableau. It is self-contained: nothing
here imports from or changes the Next.js app.

## How it fits together

```
App DB (neondb, encrypted)
  │  extract/extract_load.py  (read-only role, decrypts, full refresh)
  ▼
Analytics DB (analytics)
  raw_huskytrack.*                         sources
    │
    ├─ plaid_transactions ─▶ stg_plaid__transactions ─▶ int_plaid_transactions__posted ──┐
    ├─ plaid_accounts     ─▶ stg_plaid__accounts                          │              │
    ├─ plaid_items        ─▶ stg_plaid__items                             ▼              │
    ├─ receipts           ─▶ stg_app__receipts ───────────▶ int_receipts__bank_matched ──┤
    └─ activity_log       ─▶ stg_app__receipt_events ─────▶          ▲                   │
                                                                                         ▼
  seeds/categories.csv ──────────────────────────────────▶ int_transactions__categorized
        │                                                            │
        ▼                                                            ▼
  dim_categories                                             fct_transactions
                                                             ├─▶ agg_spend_monthly_by_category
                                                             └─▶ agg_categorization_quality

  schemas: analytics_staging (views) · analytics_intermediate (views) · analytics_marts (tables)
```

Run `dbt docs generate && dbt docs serve` for the interactive version of
this graph, with every model and column described.

### Why there's an extract step before dbt

The app encrypts spending fields (date, amount, merchant, category, ...)
with AES-256-GCM in application code (`src/lib/crypto.ts`). Postgres can't
decrypt them, so dbt, which only runs SQL, can't read them in place.
`extract/extract_load.py` is the one component that holds the key. It:

1. reads the app DB as `hk_extract`, a role that is read-only and can only
   select the specific columns analytics needs (no access tokens, card
   numbers, purposes, or auth tables);
2. decrypts those fields and drops the rest of the Plaid payload;
3. full-refreshes `raw_huskytrack` in a **separate `analytics` database**, in
   one transaction (dbt never sees a half-loaded state).

This is the standard ELT split: a loader lands raw data, and dbt only
transforms. Keeping the decrypted copy in its own database means the app DB's
at-rest encryption is unchanged, and dbt has no credentials for the app DB at
all. It cannot modify app tables even by mistake.

### Roles (created by `scripts/bootstrap_db.py`)

| Role | Database | Can do |
|---|---|---|
| `hk_extract` | `neondb` (app) | `SELECT` on listed columns only; every transaction is read-only |
| `hk_loader` | `analytics` | owns `raw_huskytrack` |
| `hk_dbt` | `analytics` | read `raw_huskytrack`; create/replace `analytics_*` schemas |
| `hk_tableau` | `analytics` | `SELECT` on `analytics_marts` only (granted by dbt each run) |

## Layers

| Layer | Materialization | Purpose |
|---|---|---|
| **sources** (`_sources.yml`) | n/a | Declares the raw tables, documents them, checks freshness. |
| **staging** `stg_` | view | One per source table: rename to snake_case, cast types, positive amount = spend. No business logic. |
| **intermediate** `int_` | view | Business logic: pending→posted dedupe, receipt-vs-bank matching, 529 eligibility, auto vs. manual categorization. |
| **marts** | table | What Tableau reads. |
| **seeds** | table | `categories.csv`: the 12 app categories and their 529 treatment. |

### Marts

- **`fct_transactions`**: one row per posted purchase. Final category,
  `is_529_eligible`, `categorization_method` (auto / manual / unclassified),
  and the detailed `category_source`.
- **`agg_spend_monthly_by_category`**: month × category, with eligibility.
- **`agg_categorization_quality`**: per month, the share of purchases
  categorized automatically, plus the rule / ai / inherited / import breakdown.
- **`dim_categories`**: category dimension; join on `category_name`.

### Business rules worth knowing

- **Pending vs. posted.** A pending charge and its posted version have
  different Plaid ids. The fact table keeps posted rows only, so each
  purchase appears once; pending charges appear once they post.
- **Receipts vs. bank feed.** Most receipts were imported from the same card's
  statements that Plaid later backfilled (424 of 427 match a bank charge).
  The bank feed is the source of record. A receipt is added to the fact
  table only if no posted bank charge has the same amount within
  `receipt_bank_match_window_days` (a var in `dbt_project.yml`, currently 7).
- **529 eligibility** comes from `seeds/categories.csv`, which mirrors
  `QUALIFIED_CATEGORIES` in `src/types.ts`. A test fails if the two drift.
- **Auto vs. manual.** Bank rows: `category_source = 'user'` is manual;
  `rule`, `ai`, `inherited` are auto. Receipts: the app doesn't record edits,
  so a receipt is manual if its category differs from the one logged at
  creation in `activity_log`, or it was confirmed in the email review queue.
- **Amounts** are always positive (spend). The app stores outflows only;
  refunds are not tracked anywhere, so they never reduce totals.

## Tests

`dbt build` runs every model and test in dependency order, and skips models
downstream of a failing test, so bad data doesn't reach the marts.

- **Generic tests** (in the `_*.yml` files): `unique` + `not_null` on every
  primary key, `accepted_values` on categories, sources, methods and
  eligibility, `relationships` from facts and staging to `dim_categories` /
  the seed / accounts, and `dbt_utils` grain and range checks.
- **Singular tests** (`tests/`):
  - `assert_no_duplicate_plaid_transactions`: no Plaid id twice, and no
    pending row alongside its posted version.
  - `assert_no_cross_source_duplicates`: no receipt in the fact duplicates a
    bank row (fixed 1-day rule, independent of the matching var).
  - `assert_marts_reconcile_to_staging`: counts and totals agree from staging
    through every mart, so nothing is lost or double counted.
  - `assert_529_eligibility_matches_app`: dbt's eligibility equals the app's
    stored flag on every row.
- **Source freshness** (`dbt source freshness`): the extract ran in the last
  26h (warn) / 50h (error); a new bank transaction arrived in the last 3
  days (warn) / 7 days (error).

## Setup (local)

Tested with Python 3.12 (also what CI uses).

```bash
cd analytics
python3.12 -m venv .venv
.venv/bin/pip install -r requirements.txt

# One time: create the analytics DB and roles. Uses the app DB owner URL
# and writes generated passwords + connection settings to analytics/.env
# (gitignored, chmod 600). Safe to re-run; existing passwords are kept.
ADMIN_DATABASE_URL='postgres://neondb_owner:...@.../neondb' \
PLAID_ENCRYPTION_KEY='...' \
  .venv/bin/python scripts/bootstrap_db.py

cp profiles.example.yml profiles.yml   # gitignored; holds no secrets anyway
.venv/bin/dbt deps
```

## Running

```bash
cd analytics
set -a; source .env; set +a        # load credentials into the shell

.venv/bin/python extract/extract_load.py   # refresh raw_huskytrack
.venv/bin/dbt source freshness
.venv/bin/dbt build                         # models + tests, prod schemas
.venv/bin/dbt build --target ci             # same, into analytics_ci_* schemas
.venv/bin/dbt build --select +fct_transactions   # one model and its parents
.venv/bin/dbt docs generate && .venv/bin/dbt docs serve
```

## CI (GitHub Actions)

`.github/workflows/dbt.yml` runs extract → `dbt deps` → `dbt source
freshness` → `dbt build` → `dbt docs generate`:

- **daily** at 14:00 UTC (scheduled workflows only run from `main`),
- on **pushes** that touch `analytics/`, and manually (`workflow_dispatch`).

Pushes to `main` and the schedule use the `prod` target. Other branches use
`ci` (`analytics_ci_*` schemas), so a branch can't overwrite the marts
Tableau reads. The docs site and run results are uploaded as an artifact.

Repository secrets (Settings → Secrets and variables → Actions); values are
in `analytics/.env`:

| Secret | Used by |
|---|---|
| `APP_DB_READER_URL` | extract (hk_extract → app DB) |
| `ANALYTICS_LOADER_URL` | extract (hk_loader → analytics DB) |
| `PLAID_ENCRYPTION_KEY` | extract only; scoped to that one step |
| `DBT_HOST`, `DBT_USER`, `DBT_PASSWORD` | dbt |

## Connecting Tableau

### Tableau Public (current setup)

Tableau Public can't connect to PostgreSQL, and everything it hosts is
**public**. Its only auto-refreshing data source is Google Sheets, so after
each production build CI runs `export/publish_marts.py --sheet`, which
writes the two **monthly aggregate** marts to a Google Sheet, one tab each:

- `spend_monthly_by_category`: Month, Category, 529 Eligibility, Transactions, Spend (USD)
- `categorization_quality`: Month, counts by method/source, Auto-categorized share

Transaction-level data (`fct_transactions`) is never published. Note that a
month x category cell with one purchase reveals that purchase's amount.

One-time setup:

1. **Google Cloud**: at console.cloud.google.com create a project, enable the
   **Google Sheets API**, create a **service account** (no roles needed), and
   under its Keys tab add a **JSON key** (downloads a file).
2. **Sheet**: create an empty Google Sheet and **share** it with the service
   account's email (`...@....iam.gserviceaccount.com`) as **Editor**. The
   sheet id is the long string in its URL between `/d/` and `/edit`.
3. **Secrets**: add `GOOGLE_SHEET_ID` and `GOOGLE_SERVICE_ACCOUNT_JSON` (the
   JSON file's contents) as repo secrets. `HK_TABLEAU_PASSWORD` is also
   required. Until the Google secrets exist, CI skips this step.
4. **Tableau Public**: Connect → Google Sheets → pick the sheet; add both
   tabs as separate data sources. When saving to Tableau Public, check
   **Keep this data in sync with Google Sheets** so it refreshes daily.

Local test without Google: `python export/publish_marts.py --csv out/`.

### Tableau Desktop (if you ever have a license)

Desktop can read the marts directly and privately: PostgreSQL connector,
server = `DBT_HOST`, database `analytics`, user `hk_tableau` (password
`HK_TABLEAU_PASSWORD` in `.env`), Require SSL on, schema `analytics_marts`.
Relate `fct_transactions` to `dim_categories` on `category_name`.

## Maintenance notes

- **Adding a column to the extract**: `raw_huskytrack` tables are created
  once and then truncated each run (dbt views depend on them, so they can't
  be dropped casually). After changing a column list in `extract_load.py`,
  drop that raw table once (as `hk_loader`, with `CASCADE`, then re-run
  extract + `dbt build`), and add the column to `scripts/bootstrap_db.py`'s
  grants if it's a new app column.
- **New category or eligibility change in the app**: update
  `seeds/categories.csv`; `assert_529_eligibility_matches_app` and the
  `accepted_values` tests will point at what's missing.
- **dbt version**: pinned to dbt Core v1 (`dbt-core==1.12.8`). dbt now
  advertises a "v2" for new installs; upgrading is a deliberate project, not a
  pin bump.
