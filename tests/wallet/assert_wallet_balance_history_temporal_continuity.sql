-- Validate continuity between consecutive wallet balance states

WITH wallet_intervals AS (
    SELECT
        source_dataset
        , consumer_id
        , wallet_id
        , from_date
        , to_date
        , LEAD(from_date) OVER (
            PARTITION BY source_dataset, consumer_id, wallet_id
            ORDER BY from_date
          ) AS next_from_date
    FROM {{ ref('int_wallet_balance_history') }}
)

SELECT
    source_dataset
    , consumer_id
    , wallet_id
    , from_date
    , to_date
    , next_from_date
    , CASE
        WHEN to_date IS NULL THEN 'PREMATURE_OPEN_ENDED_STATE'
        WHEN to_date < next_from_date THEN 'TEMPORAL_GAP'
        WHEN to_date > next_from_date THEN 'TEMPORAL_OVERLAP'
      END AS violation_type
FROM wallet_intervals
WHERE next_from_date IS NOT NULL
  AND (
         to_date IS NULL
      OR to_date != next_from_date
  )