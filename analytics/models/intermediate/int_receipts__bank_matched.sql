-- Every receipt, flagged with whether the bank feed already covers it, and
-- with how its category was set.
--
-- Receipts were largely imported from the same card's statements that Plaid
-- later backfilled, so most are the same purchases as bank transactions.
-- The bank feed is the source of record; a receipt only adds information
-- when no posted bank charge matches it (same amount, date within
-- var('receipt_bank_match_window_days')).

with receipts as (

    select * from {{ ref('stg_app__receipts') }}

),

creation_events as (

    -- One creation event per receipt (earliest, defensively).
    select distinct on (receipt_id)
        receipt_id,
        ingestion_source,
        category_at_creation
    from {{ ref('stg_app__receipt_events') }}
    order by receipt_id, created_at

),

bank as (

    select transaction_date, amount
    from {{ ref('int_plaid_transactions__posted') }}

)

select
    receipts.*,
    creation_events.ingestion_source,

    -- Receipt categories are suggested by Claude at import. The app doesn't
    -- record later edits, so a category that differs from the one logged at
    -- creation was changed by hand; a reviewed email was confirmed by hand.
    case
        when creation_events.ingestion_source = 'Email (reviewed)' then 'user'
        when receipts.category_name <> creation_events.category_at_creation then 'user'
        else 'import'
    end as category_source,

    exists (
        select 1
        from bank
        where bank.amount = receipts.amount
          and abs(bank.transaction_date - receipts.transaction_date)
              <= {{ var('receipt_bank_match_window_days') }}
    ) as is_in_bank_feed

from receipts
left join creation_events using (receipt_id)
