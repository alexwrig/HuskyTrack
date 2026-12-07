-- One row per receipt (uploaded/imported/emailed expense).

select
    id                                  as receipt_id,
    cast(date as date)                  as transaction_date,
    -- Importers store abs(amount), so receipts are already positive = spend.
    cast(amount as numeric(12, 2))      as amount,
    merchant                            as merchant_name,
    city,
    state,
    category                            as category_name,
    is_qualified                        as app_is_529_eligible,
    created_at                          as first_loaded_at,
    _loaded_at                          as extracted_at

from {{ source('app', 'receipts') }}
