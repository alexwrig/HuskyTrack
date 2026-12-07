-- Spend per month x category, with each category's 529 eligibility.
-- Eligibility is a property of the category, so month x category is the
-- grain and eligible/ineligible totals are a filter or group-by on top.

select
    transaction_month,
    category_name,
    is_529_eligible,
    count(*)            as transaction_count,
    sum(amount)         as total_amount
from {{ ref('fct_transactions') }}
group by 1, 2, 3
