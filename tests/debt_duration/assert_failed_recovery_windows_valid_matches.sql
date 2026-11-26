----------------------------------------------------------------------
-- Validate unique and reliable recovery event matches
----------------------------------------------------------------------

SELECT
    top_up_id
    , consumer_id
    , wallet_id
    , amount_eur
    , credit_match_count
    , reversal_match_count
FROM {{ ref('int_failed_recovery_windows') }}
WHERE credit_match_count IS DISTINCT FROM 1
   OR reversal_match_count IS DISTINCT FROM 1
   OR wallet_id IS NULL
   OR amount_eur <= 0
   OR amount_eur IS NULL