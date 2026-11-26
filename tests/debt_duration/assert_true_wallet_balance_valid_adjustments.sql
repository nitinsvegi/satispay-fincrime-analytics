-- Identify financially inconsistent recovery adjustments
SELECT
    consumer_id
    , wallet_id
    , from_date
    , recorded_balance_eur
    , active_failed_recovery_count
    , active_failed_recovery_amount_eur
    , true_balance_eur
FROM {{ ref('int_true_wallet_balance') }}
WHERE active_failed_recovery_count < 0
   OR active_failed_recovery_amount_eur < 0
   OR (
          active_failed_recovery_count = 0
      AND active_failed_recovery_amount_eur != 0
   )
   OR (
          active_failed_recovery_count > 0
      AND active_failed_recovery_amount_eur <= 0
   )
   OR true_balance_eur IS DISTINCT FROM (
          recorded_balance_eur
        - active_failed_recovery_amount_eur
   )