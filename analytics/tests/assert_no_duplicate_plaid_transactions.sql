-- After the pending -> posted dedupe, each bank purchase must appear once in
-- fct_transactions. Returns offending rows (a singular test passes on 0 rows):
--   1. the same plaid_transaction_id more than once, or
--   2. a row that is the pending version of another row in the fact
--      (its id is some posted row's pending_transaction_id).

with fct as (

    select plaid_transaction_id
    from {{ ref('fct_transactions') }}
    where source_system = 'plaid'

),

repeated_ids as (

    select plaid_transaction_id, 'appears ' || count(*) || ' times' as problem
    from fct
    group by 1
    having count(*) > 1

),

superseded_pending as (

    select fct.plaid_transaction_id, 'pending row whose posted version is also present' as problem
    from fct
    join {{ ref('stg_plaid__transactions') }} as posted
      on posted.pending_transaction_id = fct.plaid_transaction_id
    where not posted.is_pending

)

select * from repeated_ids
union all
select * from superseded_pending
