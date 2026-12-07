-- One row per Plaid transaction stored by the app (pending and posted).
-- Staging = rename, cast, select. No business logic lives here.

with source as (

    select * from {{ source('plaid', 'plaid_transactions') }}

),

renamed as (

    select
        -- keys
        id                                  as transaction_id,
        plaid_transaction_id,
        pending_transaction_id,
        account_id,

        -- dates
        cast(date as date)                  as transaction_date,
        cast(authorized_date as date)       as authorized_date,

        -- amount: Plaid's sign convention is positive = money out. We keep
        -- it, so across the project `amount` always means spend (> 0).
        cast(amount as numeric(12, 2))      as amount,
        iso_currency_code                   as currency_code,

        -- merchant / location
        merchant                            as merchant_name,
        merchant_edited                     as is_merchant_renamed,
        city,
        state,
        payment_channel,

        -- app categorization
        category                            as category_name,
        category_source,
        category_confidence,
        is_qualified                        as app_is_529_eligible,

        -- Plaid's own categorization (input to the app's classifier)
        plaid_category_primary,
        plaid_category_detailed,
        plaid_category_confidence,

        pending                             as is_pending,

        -- audit
        created_at                          as first_loaded_at,
        updated_at                          as last_updated_at,
        _loaded_at                          as extracted_at

    from source

)

select * from renamed
