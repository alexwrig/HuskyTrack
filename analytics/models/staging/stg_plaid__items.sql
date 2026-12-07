-- One row per linked institution (a Plaid "Item") with its sync health.

select
    id                  as plaid_item_key,
    institution_name,
    status              as sync_status,
    error_code          as sync_error_code,
    last_synced_at,
    created_at          as first_linked_at,
    _loaded_at          as extracted_at

from {{ source('plaid', 'plaid_items') }}
