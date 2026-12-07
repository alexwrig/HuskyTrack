-- How much categorization the system does on its own, per transaction month.
-- auto_categorized_share is the headline metric: auto / all transactions.

select
    transaction_month,
    count(*)                                                        as transaction_count,
    count(*) filter (where categorization_method = 'auto')          as auto_count,
    count(*) filter (where categorization_method = 'manual')        as manual_count,
    count(*) filter (where categorization_method = 'unclassified')  as unclassified_count,
    round(
        count(*) filter (where categorization_method = 'auto')::numeric / count(*), 4
    )                                                               as auto_categorized_share,

    -- Breakdown of the auto bucket, to see which mechanism is carrying it.
    count(*) filter (where category_source = 'rule')                as rule_count,
    count(*) filter (where category_source = 'ai')                  as ai_count,
    count(*) filter (where category_source = 'inherited')           as inherited_count,
    count(*) filter (where category_source = 'import')              as import_count
from {{ ref('fct_transactions') }}
group by 1
