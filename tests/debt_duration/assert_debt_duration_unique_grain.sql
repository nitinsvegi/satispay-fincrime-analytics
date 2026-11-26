-- Identify duplicate debt episodes within each consumer wallet
SELECT
    consumer_id
    , wallet_id
    , debt_episode_id
    , COUNT(*) AS row_count
FROM {{ ref('mart_debt_duration') }}
GROUP BY
      consumer_id
    , wallet_id
    , debt_episode_id
HAVING COUNT(*) > 1