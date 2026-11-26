-- Satispay - FinCrime Analytics Engineering Case Study
-- Data Quality & Financial Validation
--
-- These queries complement the automated dbt tests and validate
-- model outputs, business logic and financial reconciliation.
-- Run after successfully executing dbt build.

------------------------------------------------------------------------------------------------------------------------------
-- Staging Layer
------------------------------------------------------------------------------------------------------------------------------
-- Validating stg_c1__wallet_balance_history
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_staging.stg_c1__wallet_balance_history`
ORDER BY from_date
LIMIT 10;

------------------------------------------------------------------------------------------------------------------------------
-- Validating stg_c1__recoveries
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_staging.stg_c1__recoveries`
ORDER BY top_up_request_date
LIMIT 10;

------------------------------------------------------------------------------------------------------------------------------
-- Validating stg_c2__wallet_history
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_staging.stg_c2__wallet_history`
ORDER BY from_date

LIMIT 10;
------------------------------------------------------------------------------------------------------------------------------
-- Validating stg_c2__top_ups
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_staging.stg_c2__top_ups`
ORDER BY top_up_request_date
LIMIT 10;

------------------------------------------------------------------------------------------------------------------------------
-- Validating stg_c2__payments
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_staging.stg_c2__payments`
ORDER BY created_date
LIMIT 10;


------------------------------------------------------------------------------------------------------------------------------
-- Intermediate Layer
------------------------------------------------------------------------------------------------------------------------------
-- Validating int_wallet_balance_history
------------------------------------------------------------------------------------------------------------------------------
SELECT *
FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_balance_history`
ORDER BY source_dataset, consumer_id, wallet_id, from_date;

-- Validate uniqueness at the defined wallet balance history grain
SELECT
    source_dataset
    , consumer_id
    , wallet_id
    , from_date
    , COUNT(*) AS record_count
FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_balance_history`
GROUP BY source_dataset, consumer_id, wallet_id, from_date
HAVING COUNT(*) > 1;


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
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_balance_history`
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
  );

------------------------------------------------------------------------------------------------------------------------------
-- Validating int_failed_recovery_windows
------------------------------------------------------------------------------------------------------------------------------
-- 1: Failed Recovery Windows
SELECT
    top_up_id
    , consumer_id
    , wallet_id
    , amount_eur
    , top_up_done_date
    , top_up_failure_date
    , recovery_window_start
    , recovery_window_end
    , credit_match_count
    , reversal_match_count
FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_recovery_windows`
ORDER BY recovery_window_start;

-- 2: Validate unique and reliable recovery event matches
SELECT
    top_up_id
    , consumer_id
    , wallet_id
    , amount_eur
    , credit_match_count
    , reversal_match_count
FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_recovery_windows`
WHERE credit_match_count IS DISTINCT FROM 1
   OR reversal_match_count IS DISTINCT FROM 1
   OR wallet_id IS NULL
   OR amount_eur <= 0
   OR amount_eur IS NULL;


-- 3: Validate that wallet transitions are not reused across recovery events

-- Combine recovery credits and reversals into individual events
WITH recovery_events AS (
    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , recovery_window_start             AS event_timestamp
        , 'RECOVERY_CREDIT'                 AS event_type
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_recovery_windows`

    UNION ALL

    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , recovery_window_end               AS event_timestamp
        , 'RECOVERY_REVERSAL'               AS event_type
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_recovery_windows`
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
GROUP BY consumer_id, wallet_id, event_timestamp
HAVING COUNT(*) > 1;

-- 4: Validate that recovery reversals occur after provisional credits
SELECT
    top_up_id
    , consumer_id
    , wallet_id
    , recovery_window_start
    , recovery_window_end
FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_recovery_windows`
WHERE recovery_window_end <= recovery_window_start;

------------------------------------------------------------------------------------------------------------------------------
-- Validating int_true_wallet_balance
------------------------------------------------------------------------------------------------------------------------------
-- 1: Inspect reconstructed true wallet balance
SELECT
      consumer_id
    , wallet_id
    , currency
    , recorded_balance_eur
    , active_failed_recovery_count
    , active_failed_recovery_amount_eur
    , true_balance_eur
    , from_date
    , to_date
FROM `satispay-takehome.satispay_fincrime_intermediate.int_true_wallet_balance`
ORDER BY consumer_id, wallet_id, from_date;

-- 2: Retrieve the expected wallet balance grain
WITH expected_grain AS (
    SELECT
          consumer_id
        , wallet_id
        , from_date
        , COUNT(*) AS expected_count
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_balance_history`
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
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_true_wallet_balance`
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
   OR a.actual_count IS DISTINCT FROM 1;

-- 3: Identify financially inconsistent recovery adjustments
SELECT
      consumer_id
    , wallet_id
    , from_date
    , recorded_balance_eur
    , active_failed_recovery_count
    , active_failed_recovery_amount_eur
    , true_balance_eur
FROM `satispay-takehome.satispay_fincrime_intermediate.int_true_wallet_balance`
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
   );

------------------------------------------------------------------------------------------------------------------------------
-- Validating int_failed_top_up_windows
------------------------------------------------------------------------------------------------------------------------------
-- 1: Failed Top-Up Risk Windows
SELECT
      COUNT(*)                           AS total_failed_top_ups
    , COUNT(DISTINCT top_up_id)          AS distinct_failed_top_ups
    , SUM(amount_eur)                    AS total_failed_amount_eur
    , COUNTIF(credit_match_count != 1)   AS invalid_credit_matches
    , COUNTIF(reversal_match_count != 1) AS invalid_reversal_matches
    , COUNTIF(amount_eur <= 0)           AS invalid_amounts
    , COUNTIF(
        risk_window_end <= risk_window_start
      )                                  AS invalid_risk_windows
    , COUNT(*) * 2
        - COUNT(DISTINCT risk_window_start)
        - COUNT(DISTINCT risk_window_end) AS duplicate_boundaries
FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_top_up_windows`;


------------------------------------------------------------------------------------------------------------------------------
-- Validating int_wallet_movements
------------------------------------------------------------------------------------------------------------------------------
SELECT
    event_type
    , funding_type
    , transaction_channel
    , match_status
    , COUNT(*)                 AS movement_count
    , SUM(movement_amount_eur) AS total_movement_amount_eur
FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_movements`
GROUP BY event_type, funding_type, transaction_channel, match_status
ORDER BY event_type, funding_type, transaction_channel;

-- Merchant Payments Resulting in Negative Wallet Balances
SELECT
    consumer_id
    , wallet_id
    , transaction_id
    , event_timestamp
    , transaction_channel
    , previous_balance_eur
    , movement_amount_eur
    , balance_eur
    , GREATEST(-balance_eur, 0) AS debt_introduced_eur
FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_movements`
WHERE event_type = 'PAYMENT'
    AND transaction_channel = 'TO_BUSINESS'
    AND match_status = 'MATCHED'
    AND previous_balance_eur >= 0
    AND balance_eur < 0
ORDER BY event_timestamp;

--------------------------------------------------------------------------------
-- Validating int_sdd_debt_spending_attribution
--------------------------------------------------------------------------------
-- 1. SDD Reversal Debt Spending Attribution
SELECT
      debt_episode_id
    , failed_top_up_id
    , attribution_type
    , payment_channel
    , COUNT(*)                              AS attribution_records
    , COUNT(DISTINCT payment_id)            AS distinct_payments
    , ROUND(SUM(weighted_spending_eur), 2)  AS weighted_spending_eur
    , ROUND(SUM(attributed_debt_eur), 2)    AS attributed_debt_eur
FROM `satispay-takehome.satispay_fincrime_intermediate.int_sdd_debt_spending_attribution`
GROUP BY debt_episode_id, failed_top_up_id, attribution_type, payment_channel
ORDER BY debt_episode_id, failed_top_up_id, attribution_type, attributed_debt_eur DESC


-- 2. SDD Reversal Debt Reconciliation

WITH expected_debt AS (
    SELECT
          consumer_id
        , wallet_id
        , transaction_id                    AS failed_top_up_id

        , GREATEST(
              GREATEST(-balance_eur, NUMERIC '0')
              - GREATEST(-previous_balance_eur, NUMERIC '0')
            , NUMERIC '0'
          )                                 AS expected_debt_eur

    FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_movements`
    WHERE event_type = 'TOP_UP_FAILURE'
        AND balance_eur < 0
),
actual_debt AS (
    SELECT
          consumer_id
        , wallet_id
        , failed_top_up_id

        , SUM(
              CASE
                  WHEN attribution_type = 'SPENDING_ATTRIBUTION'
                  THEN attributed_debt_eur
                  ELSE NUMERIC '0'
              END
          )                                 AS spending_attributed_debt_eur

        , SUM(
              CASE
                  WHEN attribution_type = 'UNEXPLAINED_DEBT'
                  THEN attributed_debt_eur
                  ELSE NUMERIC '0'
              END
          )                                 AS unexplained_debt_eur

        , SUM(attributed_debt_eur)           AS total_attributed_debt_eur
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_sdd_debt_spending_attribution`
    GROUP BY consumer_id, wallet_id, failed_top_up_id
)

SELECT
      COALESCE(e.consumer_id, a.consumer_id)       AS consumer_id
    , COALESCE(e.wallet_id, a.wallet_id)           AS wallet_id
    , COALESCE(e.failed_top_up_id, a.failed_top_up_id)
                                                  AS failed_top_up_id
    , e.expected_debt_eur
    , a.spending_attributed_debt_eur
    , a.unexplained_debt_eur
    , a.total_attributed_debt_eur

    , COALESCE(e.expected_debt_eur, NUMERIC '0')
      - COALESCE(a.total_attributed_debt_eur, NUMERIC '0')
                                                  AS reconciliation_difference_eur

    , CASE
          WHEN e.failed_top_up_id IS NULL
            OR a.failed_top_up_id IS NULL
          THEN 'FAIL'

          WHEN ABS(
                   e.expected_debt_eur
                   - a.total_attributed_debt_eur
               ) > NUMERIC '0.000001'
          THEN 'FAIL'

          ELSE 'PASS'
      END                                         AS reconciliation_status

FROM expected_debt AS e
FULL OUTER JOIN actual_debt AS a
    ON e.consumer_id = a.consumer_id
    AND e.wallet_id = a.wallet_id
    AND e.failed_top_up_id = a.failed_top_up_id
ORDER BY failed_top_up_id



-- 3. SDD Debt Attribution Integrity

WITH attribution AS (
    SELECT *
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_sdd_debt_spending_attribution`
),

failed_top_ups AS (
    SELECT
          consumer_id
        , wallet_id
        , top_up_id
        , risk_window_start
        , risk_window_end

    FROM `satispay-takehome.satispay_fincrime_intermediate.int_failed_top_up_windows`
),

wallet_movements AS (
    SELECT
          consumer_id
        , wallet_id
        , event_sequence
        , ABS(movement_amount_eur)          AS movement_amount_eur

    FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_movements`

    WHERE movement_amount_eur < 0
        AND funding_type IN ('OUTGOING', 'UNKNOWN')
),

-- Identify duplicate records at the expected attribution grain.
duplicate_records AS (
    SELECT
          consumer_id
        , wallet_id
        , failed_top_up_id
        , payment_event_sequence
        , attribution_type

    FROM attribution

    GROUP BY
          consumer_id
        , wallet_id
        , failed_top_up_id
        , payment_event_sequence
        , attribution_type

    HAVING COUNT(*) > 1
),

-- Identify spending attributed outside the associated risk window.
invalid_risk_windows AS (
    SELECT a.*

    FROM attribution AS a

    LEFT JOIN failed_top_ups AS f
        ON a.consumer_id = f.consumer_id
        AND a.wallet_id = f.wallet_id
        AND a.failed_top_up_id = f.top_up_id

    WHERE a.attribution_type = 'SPENDING_ATTRIBUTION'
        AND (
               f.top_up_id IS NULL
            OR a.payment_timestamp IS NULL
            OR a.payment_timestamp < f.risk_window_start
            OR a.payment_timestamp >= f.risk_window_end
        )
),

-- Identify invalid allocation amounts.
invalid_allocations AS (
    SELECT *

    FROM attribution

    WHERE attributed_debt_eur IS NULL
        OR attributed_debt_eur <= 0
        OR (
            attribution_type = 'SPENDING_ATTRIBUTION'
            AND (
                   weighted_spending_eur IS NULL
                OR attributed_debt_eur
                   > weighted_spending_eur + NUMERIC '0.000001'
            )
        )
),

-- Aggregate spending capacity and debt across overlapping failed top-ups.
payment_allocations AS (
    SELECT
          consumer_id
        , wallet_id
        , payment_event_sequence
        , SUM(weighted_spending_eur)        AS total_weighted_spending_eur
        , SUM(attributed_debt_eur)          AS total_attributed_debt_eur

    FROM attribution
    WHERE attribution_type = 'SPENDING_ATTRIBUTION'
    GROUP BY consumer_id, wallet_id, payment_event_sequence
),

-- Identify outgoing movements allocated beyond their original amount.
invalid_payment_capacity AS (
    SELECT p.*

    FROM payment_allocations AS p
    LEFT JOIN wallet_movements AS w
        ON p.consumer_id = w.consumer_id
        AND p.wallet_id = w.wallet_id
        AND p.payment_event_sequence = w.event_sequence

    WHERE w.event_sequence IS NULL
        OR p.total_weighted_spending_eur
           > w.movement_amount_eur + NUMERIC '0.000001'
        OR p.total_attributed_debt_eur
           > w.movement_amount_eur + NUMERIC '0.000001'
)

SELECT
      (SELECT COUNT(*) FROM attribution)
          AS total_attribution_records

    , (SELECT COUNT(*) FROM duplicate_records)
          AS duplicate_attribution_records

    , (SELECT COUNT(*) FROM invalid_risk_windows)
          AS invalid_risk_window_records

    , (SELECT COUNT(*) FROM invalid_allocations)
          AS invalid_allocation_records

    , (SELECT COUNT(*) FROM invalid_payment_capacity)
          AS invalid_payment_capacity_records


--------------------------------------------------------------------------------
-- Validating int_sdd_debt_spending_attribution
--------------------------------------------------------------------------------
-- 1. Non-SDD Debt Attribution by Episode and Payment Channel

SELECT
    debt_episode_id
  , payment_channel
  , attribution_type
  , COUNT(*)                                AS debt_movements
  , SUM(attributed_debt_eur)                AS attributed_debt_eur
FROM
    `satispay-takehome.satispay_fincrime_intermediate.int_non_sdd_debt_attribution`
GROUP BY  debt_episode_id, payment_channel, attribution_type
ORDER BY debt_episode_id, attributed_debt_eur DESC;


-- 2: Non-SDD Debt Attribution Reconciliation

-- Retrieve expected non-SDD incremental debt
WITH expected_debt AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , other_incremental_debt_eur
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_debt_episodes`
)

-- Aggregate attributed non-SDD debt
, actual_debt AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , SUM(attributed_debt_eur)                   AS attributed_debt_eur
    FROM `satispay-takehome.satispay_fincrime_intermediate.int_non_sdd_debt_attribution`
    GROUP BY consumer_iD, wallet_id, debt_episode_id

)

SELECT
    COALESCE(e.debt_episode_id, a.debt_episode_id) AS debt_episode_id
  , e.other_incremental_debt_eur                   AS expected_debt_eur
  , COALESCE(a.attributed_debt_eur, 0)             AS actual_debt_eur
  , e.other_incremental_debt_eur
    - COALESCE(a.attributed_debt_eur, 0)           AS difference_eur
  , CASE
        WHEN e.debt_episode_id IS NULL
        THEN 'FAIL'
        WHEN ABS(
            e.other_incremental_debt_eur
            - COALESCE(a.attributed_debt_eur, 0)
        ) <= 0.000001
        THEN 'PASS'
        ELSE 'FAIL'
    END                                             AS reconciliation_status
FROM expected_debt AS e
FULL OUTER JOIN actual_debt AS a
    ON  e.consumer_id = a.consumer_id
    AND e.wallet_id = a.wallet_id
    AND e.debt_episode_id = a.debt_episode_id
ORDER BY debt_episode_id;


-- 3: Non-SDD Debt Attribution Integrity

WITH attribution AS (
    SELECT *
    FROM   `satispay-takehome.satispay_fincrime_intermediate.int_non_sdd_debt_attribution`
)

SELECT
    COUNT(*)                                AS total_records
  , COUNT(*) - COUNT(DISTINCT TO_JSON_STRING(
        STRUCT(
            consumer_id
          , wallet_id
          , event_sequence
        )
    ))                                      AS duplicate_grain_records
  , COUNTIF(
        attributed_debt_eur IS NULL
        OR attributed_debt_eur <= 0
        OR attributed_debt_eur > ABS(movement_amount_eur)
    )                                       AS invalid_debt_allocations
  , COUNTIF(
        event_type IN (
            'TOP_UP_FAILURE'
          , 'OPENING_BALANCE'
        )
    )                                       AS invalid_event_types
  , COUNTIF(
        attribution_type = 'DIRECT_ATTRIBUTION'
        AND (
               transaction_id IS NULL
            OR match_status IS DISTINCT FROM 'MATCHED'
            OR event_type IS DISTINCT FROM 'PAYMENT'
        )
    )                                       AS invalid_direct_attributions
  , SUM(attributed_debt_eur)                AS total_attributed_debt_eur
FROM attribution;


------------------------------------------------------------------------------------------------------------------------------
-- Validating mart_debt_duration
------------------------------------------------------------------------------------------------------------------------------

-- 1: Identify duplicate debt episodes within each consumer wallet
SELECT
      consumer_id
    , wallet_id
    , debt_episode_id
    , COUNT(*) AS row_count
FROM `satispay-takehome.satispay_fincrime_marts.mart_debt_duration`
GROUP BY consumer_id, wallet_id, debt_episode_id
HAVING COUNT(*) > 1;


-- 2: Identify debt episodes with inconsistent boundaries or durations
SELECT
    consumer_id
    , wallet_id
    , debt_episode_id
    , episode_start_timestamp
    , episode_end_timestamp
    , is_ongoing
    , duration_days
FROM `satispay-takehome.satispay_fincrime_marts.mart_debt_duration`
WHERE debt_episode_id <= 0
   OR duration_days < 0
   OR episode_end_timestamp <= episode_start_timestamp
   OR is_ongoing IS DISTINCT FROM (
          episode_end_timestamp IS NULL
   )
   OR (
          NOT is_ongoing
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

-- 3: Identify the start timestamp of the next debt episode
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
    FROM `satispay-takehome.satispay_fincrime_marts.mart_debt_duration`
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

------------------------------------------------------------------------------------------------------------------------------
-- Mart Layer
------------------------------------------------------------------------------------------------------------------------------
-- Validating mart_debt_episode_attribution
------------------------------------------------------------------------------------------------------------------------------
-- 1: Debt Episode Attribution Overview
SELECT
    debt_episode_id
  , episode_start_timestamp
  , episode_end_timestamp
  , is_ongoing
  , failed_top_up_count
  , peak_debt_eur
  , opening_debt_eur
  , sdd_reversal_debt_eur
  , other_incremental_debt_eur
  , gross_debt_eur
  , ROUND(merchant_debt_eur, 2)              AS merchant_debt_eur
  , ROUND(p2p_debt_eur, 2)                   AS p2p_debt_eur
  , ROUND(savings_debt_eur, 2)               AS savings_debt_eur
  , ROUND(other_channel_debt_eur, 2)         AS other_channel_debt_eur
  , ROUND(unattributed_debt_eur, 2)          AS unattributed_debt_eur
  , ROUND(total_allocated_debt_eur, 2)      AS total_allocated_debt_eur
  , closing_debt_eur
FROM `satispay-takehome.satispay_fincrime_marts.mart_debt_episode_attribution`
ORDER BY consumer_id, wallet_id, debt_episode_id;


-- 2: Debt Episode Financial Reconciliation

-- Calculate debt totals independently from the reported components
WITH reconciliation AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , gross_debt_eur
      , opening_debt_eur
      , total_allocated_debt_eur

      , opening_debt_eur
        + sdd_reversal_debt_eur
        + other_incremental_debt_eur        AS debt_by_origin_eur

      , merchant_debt_eur
        + p2p_debt_eur
        + savings_debt_eur
        + other_channel_debt_eur
        + unattributed_debt_eur             AS debt_by_channel_eur
    FROM `satispay-takehome.satispay_fincrime_marts.mart_debt_episode_attribution`
)

SELECT
    debt_episode_id
  , gross_debt_eur
  , debt_by_origin_eur
  , debt_by_channel_eur
  , total_allocated_debt_eur
  , gross_debt_eur
    - debt_by_origin_eur                    AS origin_difference_eur
  , total_allocated_debt_eur
    - debt_by_channel_eur                   AS channel_difference_eur
  , gross_debt_eur
    - opening_debt_eur
    - total_allocated_debt_eur              AS attribution_difference_eur

  , CASE
        WHEN ABS(gross_debt_eur - debt_by_origin_eur) <= 0.000001
         AND ABS(total_allocated_debt_eur - debt_by_channel_eur) <= 0.000001
         AND ABS(gross_debt_eur - opening_debt_eur
                 - total_allocated_debt_eur) <= 0.000001
        THEN 'PASS'
        ELSE 'FAIL'
    END                                     AS reconciliation_status
FROM reconciliation
ORDER BY consumer_id, wallet_id, debt_episode_id;

