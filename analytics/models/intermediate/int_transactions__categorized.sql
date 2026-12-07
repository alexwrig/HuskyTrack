-- All spend from both sources, with final category, 529 eligibility and
-- categorization method. One row per purchase.

with bank as (

    select
        transaction_id,
        'plaid'                     as source_system,
        plaid_transaction_id,
        account_id,
        transaction_date,
        amount,
        merchant_name,
        city,
        state,
        category_name,
        category_source,
        category_confidence,
        app_is_529_eligible,
        plaid_category_primary,
        plaid_category_detailed,
        first_loaded_at
    from {{ ref('int_plaid_transactions__posted') }}

),

receipts as (

    select
        receipt_id                  as transaction_id,
        'receipt'                   as source_system,
        null                        as plaid_transaction_id,
        null                        as account_id,
        transaction_date,
        amount,
        merchant_name,
        city,
        state,
        category_name,
        category_source,
        null::double precision      as category_confidence,
        app_is_529_eligible,
        null                        as plaid_category_primary,
        null                        as plaid_category_detailed,
        first_loaded_at
    from {{ ref('int_receipts__bank_matched') }}
    where not is_in_bank_feed

),

unioned as (

    select * from bank
    union all
    select * from receipts

),

categories as (

    select * from {{ ref('categories') }}

)

select
    unioned.*,

    -- 529 eligibility comes from the category reference data (the seed),
    -- not the app's stored flag, so the rule lives in one documented place.
    -- tests/assert_529_eligibility_matches_app.sql checks they agree.
    categories.is_529_eligible,
    categories.is_room_and_board,

    -- Collapse the detailed source into the metric that matters:
    -- did a person choose this category, or did the system?
    case
        when unioned.category_source = 'user'         then 'manual'
        when unioned.category_source = 'unclassified' then 'unclassified'
        else 'auto'
    end as categorization_method

from unioned
left join categories using (category_name)
