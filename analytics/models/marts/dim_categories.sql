-- One row per expense category. The dimension Tableau joins/filters on.

select
    category_name,
    is_529_eligible,
    is_room_and_board,
    case when is_529_eligible then 'Eligible' else 'Not eligible' end as eligibility_label,
    sort_order
from {{ ref('categories') }}
