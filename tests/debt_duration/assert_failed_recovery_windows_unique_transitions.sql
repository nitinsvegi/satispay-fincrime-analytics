----------------------------------------------------------------------
-- Validate that wallet transitions are not reused across recovery events
----------------------------------------------------------------------

-- Combine recovery credits and reversals into individual events
WITH recovery_events AS (
    SELECT
         top_up_id
        , consumer_id
        , wallet_id
        , recovery_window_start             AS event_timestamp
        , 'RECOVERY_CREDIT'                 AS event_type
    FROM {{ ref('int_failed_recovery_windows') }}

    UNION ALL

    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , recovery_window_end               AS event_timestamp
        , 'RECOVERY_REVERSAL'               AS event_type
    FROM {{ ref('int_failed_recovery_windows') }}
)

-- Identify wallet transitions assigned to multiple recovery events
SELECT
    consumer_id
    , wallet_id
    , event_timestamp
    , COUNT(*)                              AS event_count
    , ARRAY_AGG(
          STRUCT(top_up_id, event_type)
      )                                     AS recovery_events
FROM recovery_events
WHERE event_timestamp IS NOT NULL
  AND wallet_id IS NOT NULL
GROUP BY
      consumer_id
    , wallet_id
    , event_timestamp
HAVING COUNT(*) > 1