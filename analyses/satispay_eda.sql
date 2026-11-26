-- Satispay - FinCrime Analytics Engineering Case Study
-- Exploratory Data Analysis (EDA)

------------------------------------------------------------------------------------------------------------------------------
--  CHALLENGE - 1 
-- c1_wallet_balance_history - wallet balance changes over time
-- c1_recoveries - arranged top-up history
------------------------------------------------------------------------------------------------------------------------------

-- EDA 1: Wallet Balance History - Source Overview

SELECT
    COUNT(*)                                      AS total_rows
  , COUNT(DISTINCT consumer_id)                   AS distinct_consumers
  , COUNT(DISTINCT wallet_id)                     AS distinct_wallets
  , COUNTIF(consumer_id IS NULL)                  AS null_consumer_ids
  , COUNTIF(wallet_id IS NULL)                    AS null_wallet_ids
  , COUNTIF(amount_unit IS NULL)                  AS null_balance_amounts
  , COUNTIF(from_date IS NULL)                    AS null_from_dates
  , COUNTIF(to_date IS NULL)                      AS null_to_dates
  , COUNTIF(to_date <= from_date)                 AS invalid_date_intervals
  , COUNTIF(amount_unit < 0)                      AS negative_balance_rows
  , COUNTIF(amount_unit = 0)                      AS zero_balance_rows
  , COUNTIF(amount_unit > 0)                      AS positive_balance_rows
  , MIN(from_date)                                AS earliest_from_date
  , MAX(from_date)                                AS latest_from_date
  , MAX(to_date)   AS latest_to_date

FROM `satispay-takehome.satispay_fincrime_raw.c1_wallet_balance_history`;

/*
-- 10 negative balance records, but these may not represent 10 separate debt periods
-- 10 zero-balance records — need to check whether these reflect actual repayments or temporary credits from failed SDD recoveries
-- 1 open-ended record (to_date IS NULL), likely the current balance
-- date range: 31 Dec 2025 – 3 Sep 2026 (based on from_date)
*/

------------------------------------------------------------------------------------------------------------------------------
-- EDA 2: Wallet Balance History - Timeline Continuity

WITH wallet_history AS (
    SELECT
        consumer_id
      , wallet_id
      , amount_unit
      , from_date
      , to_date
      , LAG(to_date) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date, to_date
        )                                               AS previous_to_date
      , ROW_NUMBER() OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date, to_date
        )                                               AS row_num
    FROM
        `satispay-takehome.satispay_fincrime_raw.c1_wallet_balance_history`
)

SELECT
    row_num
  , amount_unit
  , from_date
  , to_date
  , previous_to_date
  , CASE
        WHEN row_num = 1 THEN 'FIRST_STATE'
        WHEN previous_to_date IS NULL THEN 'PREVIOUS_OPEN_INTERVAL'          -- An open-ended state
        WHEN from_date = previous_to_date THEN 'CONTINUOUS'                  -- The next balance state starts exactly when the previous one ends [Correctly maintained balance-state history, even if updates are infrequent]
        WHEN from_date > previous_to_date THEN 'GAP'                         -- A period is missing from the wallet history [Missing records, delayed ingestion, or incomplete history]
        WHEN from_date < previous_to_date THEN 'OVERLAP'                     -- Two balance states cover the same period [Duplicate records, incorrect validity timestamps, or concurrent updates]
    END                                                 AS timeline_status
FROM wallet_history
ORDER BY from_date;


/*
-- all 29 consecutive transitions are continuous, no gaps or overlaps
-- each balance state starts when the previous one ends
-- this suggests change-based balance tracking rather than periodic snapshots - the source update mechanism needs confimration
*/

------------------------------------------------------------------------------------------------------------------------------
-- EDA 3: Recovery Attempts
-- Understand the recovery attempts before matching them against the wallet balance history

SELECT
    top_up_id
  , consumer_id
  , amount_unit
  , status
  , sdd_status
  , top_up_done_date
  , top_up_failure_date
  , TIMESTAMP_DIFF(
        top_up_failure_date
      , top_up_done_date
      , HOUR
    )                                               AS hours_until_failure
FROM `satispay-takehome.satispay_fincrime_raw.c1_recoveries`
ORDER BY top_up_done_date, top_up_id;

/*
-- failed recoveries took approximately 46–100 hours to reverse
*/

-------------------------------------------------------------------------------------------------------------------------------
-- EDA 4: Recovery Attempts vs. Wallet Balance Changes
-- Match each recovery event against the wallet balance history and verify whether the recorded balance changed by the expected 
-- recovery amount

-- Get the previous balance for each wallet state
WITH wallet_transitions AS (
    SELECT
        consumer_id
      , wallet_id
      , from_date
      , amount_unit
      , LAG(amount_unit) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
        )                                                   AS previous_balance
    FROM
        `satispay-takehome.satispay_fincrime_raw.c1_wallet_balance_history`
)

-- Calculate the balance change between consecutive states
, balance_changes AS (

    SELECT
        consumer_id
      , wallet_id
      , from_date
      , previous_balance
      , amount_unit                                         AS new_balance
      , amount_unit - previous_balance                      AS balance_change
    FROM
        wallet_transitions
    WHERE
        previous_balance IS NOT NULL
)

-- Convert recovery attempts into credit and failure events
-- A single recovery top_up_id can have both a CREDIT event and a FAILURE event
-- sdd_status : tells us the final outcome of a recovery attempt: FAILED or SETTLED
-- event_type : tells us what happened to the wallet balance at a particular timestamp: CREDIT or FAILURE
, recovery_events AS (

    SELECT
        top_up_id
      , consumer_id
      , amount_unit                                         AS recovery_amount
      , sdd_status                                        
      , 'CREDIT'                                            AS event_type
      , top_up_done_date                                    AS event_timestamp
      , amount_unit                                         AS expected_balance_change
    FROM
        `satispay-takehome.satispay_fincrime_raw.c1_recoveries`
    WHERE
        top_up_done_date IS NOT NULL

    UNION ALL

    SELECT
        top_up_id
      , consumer_id
      , amount_unit                                         AS recovery_amount
      , sdd_status
      , 'FAILURE'                                           AS event_type
      , top_up_failure_date                                 AS event_timestamp
      , -amount_unit                                        AS expected_balance_change
    FROM
        `satispay-takehome.satispay_fincrime_raw.c1_recoveries`
    WHERE
        top_up_failure_date IS NOT NULL

)

-- Match recovery events to wallet transitions within 1 second
, matched_events AS (
    SELECT
        r.*
      , w.wallet_id
      , w.from_date                                         AS wallet_transition_timestamp
      , w.previous_balance
      , w.new_balance
      , w.balance_change
      , TIMESTAMP_DIFF(
            r.event_timestamp
          , w.from_date
          , MILLISECOND
        )                                                   AS timestamp_difference_ms
    FROM recovery_events AS r
    LEFT JOIN balance_changes AS w
      ON  r.consumer_id = w.consumer_id
      AND ABS(TIMESTAMP_DIFF(
              r.event_timestamp
            , w.from_date
            , MILLISECOND
          )) <= 1000
    QUALIFY
        ROW_NUMBER() OVER (
            PARTITION BY r.top_up_id, r.event_type
            ORDER BY
                ABS(TIMESTAMP_DIFF(
                    r.event_timestamp
                  , w.from_date
                  , MILLISECOND
                ))
              , w.wallet_id
        ) = 1
)

SELECT
    top_up_id
  , event_type
  , sdd_status
  , recovery_amount
  , event_timestamp
  , wallet_transition_timestamp
  , previous_balance
  , new_balance
  , expected_balance_change
  , balance_change
  , timestamp_difference_ms
  , CASE
        WHEN wallet_transition_timestamp IS NULL THEN 'NO_MATCH'
        WHEN balance_change = expected_balance_change THEN 'MATCH'
        ELSE 'AMOUNT_MISMATCH'
    END                                                     AS reconciliation_status
FROM matched_events
ORDER BY event_timestamp, event_type;

/*
-- every recovery event matched wallet transitions
-- timestamp differences are smaller than our one-second matching tolerance - supporting event-level reconciliation
-- recovery events can therefore be used to adjust the recorded balance when reconstructing debt exposure
*/

------------------------------------------------------------------------------------------------------------------------------
--  CHALLENGE - 2

-- c2_wallet_history — wallet activity alongside top-ups and payments [helps us reconcile balance changes and identify debt episodes]
-- c2_top_ups — top-up transactions [identifies failed funding and other wallet inflows]
-- c2_payments — payment transactions [identifies outgoing payments and their channels]
------------------------------------------------------------------------------------------------------------------------------

-- EDA 1: Failed Top-Ups and Risk Windows

SELECT
    consumer_id
    , top_up_id
    , type
    , source_type
    , destination_type
    , amount_eur
    , status
    , sdd_status
    , top_up_done_date
    , top_up_failure_date
    , TIMESTAMP_DIFF(
        top_up_failure_date
        , top_up_done_date
        , HOUR
      ) AS risk_window_hours
FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
WHERE status = 'FAILED'
    AND top_up_done_date IS NOT NULL
    AND top_up_failure_date IS NOT NULL
ORDER BY top_up_done_date;

/*
-- there are overlapping risk windows
*/

-------------------------------------------------------------------------------------------------------------------------------
-- EDA 2: Wallet Balance Before Failed Top-Ups

-- Get the balance immediately before each wallet change
WITH wallet_transitions AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , balance_eur
        , LAG(balance_eur) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
          ) AS previous_balance
    FROM `satispay-takehome.satispay_fincrime_raw.c2_wallet_history`
)

-- Identify failed top-ups that were credited to the wallet
, failed_top_ups AS (
    SELECT
        consumer_id
        , top_up_id
        , amount_eur
        , top_up_done_date
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE status = 'FAILED'
        AND top_up_done_date IS NOT NULL
)

SELECT
    t.top_up_id
    , t.top_up_done_date
    , t.amount_eur
    , w.previous_balance                       AS balance_before_credit
    , w.balance_eur                            AS balance_after_credit
    , w.balance_eur - w.previous_balance       AS actual_balance_change
    , CASE
        WHEN w.from_date IS NULL THEN 'NO_MATCH'
        WHEN ROUND(w.balance_eur - w.previous_balance, 2)
             = ROUND(t.amount_eur, 2) THEN 'MATCH'
        ELSE 'AMOUNT_MISMATCH'
      END AS reconciliation_status
FROM failed_top_ups AS t
LEFT JOIN wallet_transitions AS w
    ON t.consumer_id = w.consumer_id
    AND ABS(
        TIMESTAMP_DIFF(t.top_up_done_date, w.from_date, MILLISECOND)
    ) <= 1000
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY t.top_up_id
    ORDER BY ABS(
        TIMESTAMP_DIFF(t.top_up_done_date, w.from_date, MILLISECOND)
    )
) = 1 -- selects the closest transition, not necessarily the correct transaction
ORDER BY t.top_up_done_date;

/*
-- some of the credited funds were used to offset an existing negative balance, rather than becoming available for new spending
*/

-------------------------------------------------------------------------------------------------------------------------------
-- EDA 3: Payments During Failed Top-Up Risk Windows

-- Identify the period when each failed top-up was available in the wallet.
WITH failed_top_ups AS (
    SELECT
        consumer_id
        , top_up_id
        , CAST(amount_eur AS NUMERIC) AS top_up_amount_eur
        , top_up_done_date
        , top_up_failure_date
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE status = 'FAILED'
        AND sdd_status = 'FAILED'
        AND top_up_done_date IS NOT NULL
        AND top_up_failure_date IS NOT NULL

)

-- Find outgoing payments made while each failed top-up was available.
, payments_in_risk_window AS (
    SELECT
        t.consumer_id
        , t.top_up_id
        , t.top_up_amount_eur
        , p.payment_id
        , p.type AS payment_type
        , CAST(p.total_amount_eur AS NUMERIC) AS payment_amount_eur
        , p.created_date
    FROM failed_top_ups AS t
    INNER JOIN `satispay-takehome.satispay_fincrime_raw.c2_payments` AS p
        ON t.consumer_id = p.sender_id
        AND p.created_date >= t.top_up_done_date
        AND p.created_date < t.top_up_failure_date
)

SELECT
    top_up_id
    , top_up_amount_eur
    , payment_type
    , COUNT(DISTINCT payment_id) AS total_payments
    , ROUND(SUM(payment_amount_eur), 2) AS total_payment_amount_eur
    , MIN(created_date) AS first_payment_date
    , MAX(created_date) AS last_payment_date
FROM payments_in_risk_window
GROUP BY top_up_id, top_up_amount_eur, payment_type
ORDER BY top_up_id, total_payment_amount_eur DESC;

/*
-- spending exceeds the individual failed top-up amounts
-- risk windows overlap, so the same payment can appear against multiple failed top-ups
-- TO_BUSINESS and TO_CONSUMER are payment channels, while SAVING_DEPOSIT represents transfers into savings
-- need to process top-ups and payments in chronological order when building our allocation logic
*/

-------------------------------------------------------------------------------------------------------------------------------
-- EDA 4: Other Incoming Funds During Risk Windows


-- Identify the risk window for each failed top-up
WITH failed_top_ups AS (
    SELECT
        consumer_id
        , top_up_id
        , CAST(amount_eur AS NUMERIC) AS failed_amount_eur
        , top_up_done_date
        , top_up_failure_date
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE status = 'FAILED'
        AND sdd_status = 'FAILED'
        AND top_up_done_date IS NOT NULL
        AND top_up_failure_date IS NOT NULL

)

-- Identify completed wallet inflows from other funding sources
, successful_top_ups AS (
    SELECT
        consumer_id
        , top_up_id
        , type
        , source_type
        , destination_type
        , CAST(amount_eur AS NUMERIC) AS amount_eur
        , top_up_done_date
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE status = 'DONE'
        AND destination_type = 'WALLET'
        AND top_up_done_date IS NOT NULL
)

SELECT
    f.top_up_id              AS failed_top_up_id
    , f.failed_amount_eur
    , s.top_up_id            AS incoming_top_up_id
    , s.type                 AS incoming_type
    , s.source_type
    , s.destination_type
    , s.amount_eur           AS incoming_amount_eur
    , s.top_up_done_date     AS incoming_date
FROM failed_top_ups AS f
INNER JOIN successful_top_ups AS s
    ON f.consumer_id = s.consumer_id
    AND s.top_up_done_date >= f.top_up_done_date
    AND s.top_up_done_date < f.top_up_failure_date
ORDER BY f.top_up_done_date, s.top_up_done_date;

/*
results:
-- customer received other funds during both failed top-up periods
-- includes completed IBAN top-ups and savings withdrawals
-- some incoming transactions appear more than once because the risk windows overlap - need to account for these funds before deciding how much spending came from failed top-ups
-- order of transactions matters, as funds received later could not have been used for earlier payments
*/


-------------------------------------------------------------------------------------------------------------------------------
-- EDA 5: Reconcile Wallet Balance Changes with Transactions

-- Calculate the balance change for each wallet state
WITH wallet_transitions AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , CAST(balance_eur AS NUMERIC) AS current_balance
        , LAG(CAST(balance_eur AS NUMERIC)) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
          ) AS previous_balance
    FROM `satispay-takehome.satispay_fincrime_raw.c2_wallet_history`
)

-- Exclude the first state, which has no preceding balance
, balance_changes AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , current_balance - previous_balance AS balance_change
    FROM wallet_transitions
    WHERE previous_balance IS NOT NULL
)

, transaction_events AS (

    -- Record funds credited to the wallet, including provisional credits
    SELECT
        consumer_id
        , top_up_id AS transaction_id
        , 'TOP_UP_CREDIT' AS event_type
        , top_up_done_date AS event_timestamp
        , CAST(amount_eur AS NUMERIC) AS expected_balance_change
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE destination_type = 'WALLET'
        AND top_up_done_date IS NOT NULL

    UNION ALL

    -- Record the reversal when a provisionally credited top-up fails
    SELECT
        consumer_id
        , top_up_id AS transaction_id
        , 'TOP_UP_FAILURE' AS event_type
        , top_up_failure_date AS event_timestamp
        , -CAST(amount_eur AS NUMERIC) AS expected_balance_change
    FROM `satispay-takehome.satispay_fincrime_raw.c2_top_ups`
    WHERE status = 'FAILED'
        AND top_up_done_date IS NOT NULL
        AND top_up_failure_date IS NOT NULL

    UNION ALL

    -- Record outgoing payments and transfers from the wallet
    SELECT
        sender_id AS consumer_id
        , payment_id AS transaction_id
        , type AS event_type
        , created_date AS event_timestamp
        , -CAST(total_amount_eur AS NUMERIC) AS expected_balance_change
    FROM `satispay-takehome.satispay_fincrime_raw.c2_payments`
    WHERE sender_type = 'CONSUMER'
        AND created_date IS NOT NULL
)

-- Match each transaction to the nearest wallet change within one second
, matched_events AS (
    SELECT
        t.transaction_id
        , t.event_type
        , t.event_timestamp
        , t.expected_balance_change
        , w.from_date AS wallet_transition_timestamp
        , w.balance_change
        , ABS(TIMESTAMP_DIFF(
            t.event_timestamp
            , w.from_date
            , MILLISECOND
          )) AS timestamp_difference_ms
    FROM transaction_events AS t
    LEFT JOIN balance_changes AS w
        ON t.consumer_id = w.consumer_id
        AND ABS(TIMESTAMP_DIFF(
            t.event_timestamp
            , w.from_date
            , MILLISECOND
        )) <= 1000
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY t.transaction_id, t.event_type
        ORDER BY ABS(TIMESTAMP_DIFF(
            t.event_timestamp
            , w.from_date
            , MILLISECOND
        ))
    ) = 1
)

SELECT
    event_type
    , COUNT(*) AS total_events
    , COUNTIF(
        wallet_transition_timestamp IS NOT NULL
        AND balance_change = expected_balance_change
      ) AS matched_events
    , COUNTIF(
        wallet_transition_timestamp IS NOT NULL
        AND balance_change != expected_balance_change
      ) AS amount_mismatches
    , COUNTIF(
        wallet_transition_timestamp IS NULL
      ) AS unmatched_events
FROM matched_events
GROUP BY event_type
ORDER BY event_type;

/*
results:
-- top-ups and their reversals reconcile
-- savings deposits and consumer transfers reconcile
-- only 6 of the 40 business payments matched within one second
*/

-------------------------------------------------------------------------------------------------------------------------------
-- EDA 6: Investigate Unmatched Business Payments

-- Calculate the balance change for each wallet state
WITH wallet_transitions AS (
    SELECT
        consumer_id
        , wallet_id
        , from_date
        , CAST(balance_eur AS NUMERIC) AS current_balance
        , LAG(CAST(balance_eur AS NUMERIC)) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
          ) AS previous_balance
    FROM `satispay-takehome.satispay_fincrime_raw.c2_wallet_history`

)

-- Keep wallet transitions with a known previous balance
, balance_changes AS (
    SELECT
        consumer_id
        , from_date
        , current_balance - previous_balance AS balance_change
    FROM wallet_transitions
    WHERE previous_balance IS NOT NULL
)

-- Select outgoing merchant payments
, business_payments AS (
    SELECT
        sender_id AS consumer_id
        , payment_id
        , created_date
        , CAST(total_amount_eur AS NUMERIC) AS payment_amount_eur
    FROM `satispay-takehome.satispay_fincrime_raw.c2_payments`
    WHERE sender_type = 'CONSUMER'
        AND type = 'TO_BUSINESS'
)

-- Find payments without a wallet transition within one second
, unmatched_payments AS (
    SELECT
        p.*
    FROM business_payments AS p
    WHERE NOT EXISTS (
        SELECT 1
        FROM balance_changes AS w
        WHERE w.consumer_id = p.consumer_id
            AND ABS(TIMESTAMP_DIFF(
                p.created_date
                , w.from_date
                , MILLISECOND
            )) <= 1000
    )
)

 -- Find wallet changes with the same amount as each unmatched payment
, candidate_matches AS (
    SELECT
        p.payment_id
        , p.created_date
        , p.payment_amount_eur
        , w.from_date AS wallet_transition_timestamp
        , w.balance_change
        , TIMESTAMP_DIFF(
            w.from_date
            , p.created_date
            , SECOND
          ) AS delay_seconds
    FROM unmatched_payments AS p
    LEFT JOIN balance_changes AS w
        ON p.consumer_id = w.consumer_id
        AND w.balance_change = -p.payment_amount_eur
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY p.payment_id
        ORDER BY
            ABS(TIMESTAMP_DIFF(
                w.from_date
                , p.created_date
                , MILLISECOND
            ))
            , w.from_date
    ) = 1
)

SELECT
    payment_id
    , created_date
    , payment_amount_eur
    , wallet_transition_timestamp
    , balance_change
    , delay_seconds
    , CASE
        WHEN wallet_transition_timestamp IS NULL
            THEN 'NO_AMOUNT_MATCH'
        WHEN delay_seconds > 1
            THEN 'WALLET_UPDATED_LATER'
        WHEN delay_seconds < -1
            THEN 'WALLET_UPDATED_EARLIER'
        ELSE 'WITHIN_1_SECOND'
      END AS match_status
FROM candidate_matches
ORDER BY
    created_date;

/*
results:
-- all 34 previously unmatched business payments now have a candidate wallet balance change
-- wallet changes occur 2 to 75 seconds after payment creation; original one-second matching window was too restrictive
-- matches are based on amount and timing, not a shared transaction ID
*/


--------------------------------------------------------------------------------
-- EDA 7: Financial Impact of Failed SDD Reversals

SELECT
    consumer_id
    , wallet_id
    , transaction_id                         AS failed_top_up_id
    , event_sequence
    , event_timestamp                        AS reversal_timestamp
    , ABS(movement_amount_eur)               AS failed_top_up_amount_eur
    , previous_balance_eur
    , balance_eur
    , GREATEST(
          -previous_balance_eur
        , NUMERIC '0'
      )                                      AS debt_before_reversal_eur
    , GREATEST(
          -balance_eur
        , NUMERIC '0'
      )                                      AS debt_after_reversal_eur
    , GREATEST(
          -balance_eur
        , NUMERIC '0'
      )
      - GREATEST(
            -previous_balance_eur
          , NUMERIC '0'
        )                                    AS incremental_debt_eur

FROM `satispay-takehome.satispay_fincrime_intermediate.int_wallet_movements`
WHERE event_type = 'TOP_UP_FAILURE'
ORDER BY consumer_id, wallet_id, event_sequence;

--------------------------------------------------------------------------------
