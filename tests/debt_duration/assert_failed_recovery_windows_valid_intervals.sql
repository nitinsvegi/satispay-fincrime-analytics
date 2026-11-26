----------------------------------------------------------------------
-- Validate that recovery reversals occur after provisional credits
----------------------------------------------------------------------

SELECT
    top_up_id
    , consumer_id
    , wallet_id
    , recovery_window_start
    , recovery_window_end
FROM {{ ref('int_failed_recovery_windows') }}
WHERE recovery_window_end <= recovery_window_start