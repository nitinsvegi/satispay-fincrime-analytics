-- Identify debt episodes with inconsistent boundaries or durations
SELECT
    consumer_id
    , wallet_id
    , debt_episode_id
    , episode_start_timestamp
    , episode_end_timestamp
    , is_ongoing
    , duration_days
FROM {{ ref('mart_debt_duration') }}
WHERE debt_episode_id <= 0
   OR duration_days < 0
   OR episode_end_timestamp <= episode_start_timestamp
   OR is_ongoing IS DISTINCT FROM (episode_end_timestamp IS NULL)
   OR (NOT is_ongoing
       AND duration_days IS DISTINCT FROM (
            CAST(
                TIMESTAMP_DIFF(
                      episode_end_timestamp
                    , episode_start_timestamp
                    , MICROSECOND
                ) AS NUMERIC
            ) / 86400000000
          )
   )