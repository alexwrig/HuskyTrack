-- One row per linked bank account.

select
    account_id,
    id                  as account_key,
    item_id             as plaid_item_key,
    type                as account_type,
    subtype             as account_subtype,
    created_at          as first_linked_at,
    _loaded_at          as extracted_at

from {{ source('plaid', 'plaid_accounts') }}
