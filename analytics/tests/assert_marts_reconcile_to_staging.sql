-- Money must not appear or vanish between layers. Each check compares a
-- count and a total; any row returned is a mismatch.
--   1. fct bank rows      == posted rows in staging
--   2. fct receipt rows   == staged receipts not covered by the bank feed,
--      and covered + not covered == all staged receipts (none dropped)
--   3. monthly agg        == fct, per month
--   4. quality agg counts == fct counts, per month

with stg_posted as (
    select count(*) as n, sum(amount) as amt
    from {{ ref('stg_plaid__transactions') }} where not is_pending
),
fct_plaid as (
    select count(*) as n, coalesce(sum(amount), 0) as amt
    from {{ ref('fct_transactions') }} where source_system = 'plaid'
),
stg_receipts as (
    select count(*) as n, sum(amount) as amt from {{ ref('stg_app__receipts') }}
),
receipts_split as (
    select
        count(*) filter (where is_in_bank_feed)                         as n_covered,
        count(*) filter (where not is_in_bank_feed)                     as n_uncovered,
        coalesce(sum(amount) filter (where is_in_bank_feed), 0)         as amt_covered,
        coalesce(sum(amount) filter (where not is_in_bank_feed), 0)     as amt_uncovered
    from {{ ref('int_receipts__bank_matched') }}
),
fct_receipts as (
    select count(*) as n, coalesce(sum(amount), 0) as amt
    from {{ ref('fct_transactions') }} where source_system = 'receipt'
),
fct_monthly as (
    select transaction_month, count(*) as n, sum(amount) as amt
    from {{ ref('fct_transactions') }} group by 1
),
agg_monthly as (
    select transaction_month, sum(transaction_count) as n, sum(total_amount) as amt
    from {{ ref('agg_spend_monthly_by_category') }} group by 1
),
quality as (
    select transaction_month, transaction_count,
           auto_count + manual_count + unclassified_count as method_total
    from {{ ref('agg_categorization_quality') }}
)

select 'fct bank rows vs staging posted' as check_name, null::date as month
from stg_posted, fct_plaid
where stg_posted.n <> fct_plaid.n or stg_posted.amt <> fct_plaid.amt

union all
select 'receipts lost between staging and matching', null
from stg_receipts, receipts_split
where stg_receipts.n <> receipts_split.n_covered + receipts_split.n_uncovered
   or stg_receipts.amt <> receipts_split.amt_covered + receipts_split.amt_uncovered

union all
select 'fct receipt rows vs uncovered receipts', null
from fct_receipts, receipts_split
where fct_receipts.n <> receipts_split.n_uncovered or fct_receipts.amt <> receipts_split.amt_uncovered

union all
select 'agg_spend_monthly_by_category vs fct', coalesce(f.transaction_month, a.transaction_month)
from fct_monthly f
full outer join agg_monthly a using (transaction_month)
where f.n is distinct from a.n or f.amt is distinct from a.amt

union all
select 'agg_categorization_quality vs fct', coalesce(f.transaction_month, q.transaction_month)
from fct_monthly f
full outer join quality q using (transaction_month)
where f.n is distinct from q.transaction_count or q.transaction_count <> q.method_total
