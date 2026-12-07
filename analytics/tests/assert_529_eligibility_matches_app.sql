-- dbt decides 529 eligibility from the categories seed; the app stores its
-- own flag (from QUALIFIED_CATEGORIES in src/types.ts) on every row. If they
-- disagree, the seed and the app's rules have drifted: update
-- seeds/categories.csv to match the app. Returns disagreeing rows.

select
    categorized.transaction_id,
    categorized.category_name,
    categorized.is_529_eligible     as dbt_is_529_eligible,
    categorized.app_is_529_eligible
from {{ ref('int_transactions__categorized') }} as categorized
where categorized.is_529_eligible is distinct from categorized.app_is_529_eligible
