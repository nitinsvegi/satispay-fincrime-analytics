-- Validate that closed balance intervals have a positive duration

SELECT
    source_dataset
    , consumer_id
    , wallet_id
    , from_date
    , to_date
FROM {{ ref('int_wallet_balance_history') }}
WHERE to_date IS NOT NULL
  AND to_date <= from_date