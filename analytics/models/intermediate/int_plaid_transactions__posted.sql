-- Posted Plaid transactions only: one row per real purchase.
--
-- Pending -> posted dedupe: when a pending charge posts, Plaid issues a NEW
-- transaction_id (pointing back via pending_transaction_id) and removes the
-- pending one, which the app then deletes. Between syncs, or if a removal
-- were ever missed, both rows could exist. Keeping only posted rows means
-- every purchase appears exactly once; still-pending charges join the fact
-- table once they post. tests/assert_no_duplicate_plaid_transactions.sql
-- checks this holds.

select *
from {{ ref('stg_plaid__transactions') }}
where not is_pending
