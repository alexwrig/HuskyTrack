-- A receipt in fct_transactions must not be the same purchase as a bank row
-- already there. Deliberately independent of var('receipt_bank_match_window_days'):
-- a fixed, strict rule (same amount, dated within 1 day) so a bad var value
-- or a broken matching model can't silently double count spend.

select
    receipt.transaction_id  as receipt_transaction_id,
    bank.transaction_id     as bank_transaction_id,
    receipt.amount,
    receipt.transaction_date
from {{ ref('fct_transactions') }} as receipt
join {{ ref('fct_transactions') }} as bank
  on bank.source_system = 'plaid'
 and bank.amount = receipt.amount
 and abs(bank.transaction_date - receipt.transaction_date) <= 1
where receipt.source_system = 'receipt'
