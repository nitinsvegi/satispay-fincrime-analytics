-- Validate uniqueness at the defined wallet balance history grain

SELECT
    source_dataset
    , consumer_id
    , wallet_id
    , from_date
    , COUNT(*) AS record_count
FROM {{ ref('int_wallet_balance_history') }}
GROUP BY source_dataset, consumer_id, wallet_id, from_date
HAVING COUNT(*) > 1