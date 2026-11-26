-- Retrieve the expected wallet balance grain
WITH expected_grain AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , COUNT(*) AS expected_count
    FROM {{ ref('int_wallet_balance_history') }}
    WHERE source_dataset = 'challenge_1'
    GROUP BY
          consumer_id
        , wallet_id
        , from_date
),

-- Retrieve the reconstructed wallet balance grain
actual_grain AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , COUNT(*) AS actual_count
    FROM {{ ref('int_true_wallet_balance') }}
    GROUP BY
          consumer_id
        , wallet_id
        , from_date
)

-- Identify missing, unexpected or duplicated wallet states
SELECT
    COALESCE(e.consumer_id, a.consumer_id) AS consumer_id
    , COALESCE(e.wallet_id, a.wallet_id)     AS wallet_id
    , COALESCE(e.from_date, a.from_date)     AS from_date
    , e.expected_count
    , a.actual_count
FROM expected_grain AS e
FULL OUTER JOIN actual_grain AS a
    ON  e.consumer_id = a.consumer_id
    AND e.wallet_id   = a.wallet_id
    AND e.from_date   = a.from_date
WHERE e.expected_count IS DISTINCT FROM 1
   OR a.actual_count IS DISTINCT FROM 1