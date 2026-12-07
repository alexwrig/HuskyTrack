-- One row per posted purchase: every posted bank transaction, plus receipts
-- the bank feed doesn't cover. Positive amount = spend.

select
    transaction_id,
    source_system,
    plaid_transaction_id,
    account_id,
    transaction_date,
    cast(date_trunc('month', transaction_date) as date) as transaction_month,
    amount,
    merchant_name,
    city,
    state,
    category_name,
    is_529_eligible,
    is_room_and_board,
    categorization_method,
    category_source,
    category_confidence,
    plaid_category_primary,
    plaid_category_detailed,
    first_loaded_at
from {{ ref('int_transactions__categorized') }}
