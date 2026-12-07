-- One row per receipt-creation event from the app's activity log.

select
    id                  as event_id,
    receipt_id,
    source              as ingestion_source,
    category            as category_at_creation,
    created_at          as created_at,
    _loaded_at          as extracted_at

from {{ source('app', 'activity_log') }}
