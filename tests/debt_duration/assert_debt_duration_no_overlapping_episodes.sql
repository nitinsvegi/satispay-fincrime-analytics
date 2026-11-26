-- Identify the start timestamp of the next debt episode
WITH episode_sequence AS (
    SELECT
        consumer_id
        , wallet_id
        , debt_episode_id
        , episode_start_timestamp
        , episode_end_timestamp
        , LEAD(episode_start_timestamp) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY episode_start_timestamp, debt_episode_id
          ) AS next_episode_start_timestamp
    FROM {{ ref('mart_debt_duration') }}
)

-- Identify overlapping episodes or premature open-ended episodes
SELECT
    consumer_id
    , wallet_id
    , debt_episode_id
    , episode_start_timestamp
    , episode_end_timestamp
    , next_episode_start_timestamp
FROM episode_sequence
WHERE next_episode_start_timestamp IS NOT NULL
  AND (
         episode_end_timestamp IS NULL
      OR episode_end_timestamp >= next_episode_start_timestamp
  )