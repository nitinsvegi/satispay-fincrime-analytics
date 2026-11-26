{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'event_timestamp',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by = ['consumer_id', 'wallet_id'],
        contract = {'enforced': true},
        tags = ['intermediate', 'debt_attribution']
    )
}}

-- Retrieve the wallet balance history
WITH wallet_history AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , balance_eur
        , previous_balance_eur
        , balance_change_eur
        , from_date AS event_timestamp
    FROM {{ ref('int_wallet_balance_history') }}
    WHERE source_dataset = 'challenge_2'
),

-- Retrieve validated failed top-up risk windows
failed_top_ups AS (
    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , amount_eur
        , risk_window_start
        , risk_window_end
    FROM {{ ref('int_failed_top_up_windows') }}
),

-- Retrieve successful top-ups representing genuine wallet funding
genuine_top_ups AS (
    SELECT
        t.top_up_id
        , t.consumer_id
        , t.amount_eur
        , t.source_type
        , t.top_up_done_date
    FROM {{ ref('stg_c2__top_ups') }} AS t
    LEFT JOIN failed_top_ups AS f
        ON t.top_up_id = f.top_up_id
    WHERE f.top_up_id IS NULL
        AND t.status = 'DONE'
        AND t.sdd_status = 'SETTLED'
        AND t.destination_type = 'WALLET'
),

-- Retrieve outgoing consumer payments
payments AS (
    SELECT
         payment_id
        , sender_id AS consumer_id
        , type
        , total_amount_eur
        , created_date
    FROM {{ ref('stg_c2__payments') }}
    WHERE sender_type = 'CONSUMER'
),

-- Standardise transactions and define EDA-informed matching tolerances
transaction_events AS (
    SELECT
        top_up_id          AS transaction_id
        , consumer_id
        , wallet_id          AS expected_wallet_id
        , 'TOP_UP_CREDIT'    AS event_type
        , 'PROVISIONAL'      AS funding_type
        , 'IBAN'             AS transaction_channel
        , amount_eur         AS movement_amount_eur
        , risk_window_start  AS transaction_timestamp
        , 0                  AS tolerance_before_seconds
        , 0                  AS tolerance_after_seconds
    FROM failed_top_ups

    UNION ALL

    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , 'TOP_UP_FAILURE'
        , 'REVERSAL'
        , 'IBAN'
        , -amount_eur
        , risk_window_end
        , 0
        , 0
    FROM failed_top_ups

    UNION ALL

    SELECT
        top_up_id
        , consumer_id
        , CAST(NULL AS STRING)
        , 'TOP_UP_CREDIT'
        , 'GENUINE'
        , source_type
        , amount_eur
        , top_up_done_date
        , 1
        , 1
    FROM genuine_top_ups

    UNION ALL

    SELECT
        payment_id
        , consumer_id
        , CAST(NULL AS STRING)
        , 'PAYMENT'
        , 'OUTGOING'
        , type
        , -total_amount_eur
        , created_date
        , 1
        , CASE
            WHEN type = 'TO_BUSINESS' THEN 90
            ELSE 1
          END
    FROM payments
),

-- Identify candidate matches using consumer, signed amount and timing
candidate_matches AS (
    SELECT
        w.consumer_id
        , w.wallet_id
        , w.event_timestamp
        , t.transaction_id
        , t.event_type
        , t.funding_type
        , t.transaction_channel
        , t.transaction_timestamp
        , COUNT(*) OVER (
            PARTITION BY
                  t.consumer_id
                , t.transaction_id
                , t.event_type
          ) AS transaction_match_count
        , COUNT(*) OVER (
            PARTITION BY
                  w.consumer_id
                , w.wallet_id
                , w.event_timestamp
          ) AS movement_match_count
    FROM wallet_history AS w
    INNER JOIN transaction_events AS t
        ON w.consumer_id = t.consumer_id
        AND w.balance_change_eur = t.movement_amount_eur
        AND (
               t.expected_wallet_id IS NULL
            OR w.wallet_id = t.expected_wallet_id
        )
        AND w.event_timestamp BETWEEN
            TIMESTAMP_SUB(
                  t.transaction_timestamp
                , INTERVAL t.tolerance_before_seconds SECOND
            )
            AND TIMESTAMP_ADD(
                  t.transaction_timestamp
                , INTERVAL t.tolerance_after_seconds SECOND
            )
),

-- Retain only unambiguous one-to-one transaction matches
valid_matches AS (
    SELECT *
    FROM candidate_matches
    WHERE transaction_match_count = 1
        AND movement_match_count = 1
),

-- Identify wallet movements with ambiguous transaction matches
ambiguous_matches AS (
    SELECT DISTINCT
          consumer_id
        , wallet_id
        , event_timestamp
    FROM candidate_matches
    WHERE transaction_match_count > 1
        OR movement_match_count > 1
),

-- Preserve and classify all wallet movements in chronological order
final AS (
    SELECT
        w.consumer_id
        , w.wallet_id
        , w.currency
        , ROW_NUMBER() OVER (
            PARTITION BY w.consumer_id, w.wallet_id
            ORDER BY w.event_timestamp
          )                                                AS event_sequence
        , w.event_timestamp
        , v.transaction_timestamp
        , v.transaction_id
        , CASE
            WHEN w.previous_balance_eur IS NULL
                THEN 'OPENING_BALANCE'
            ELSE COALESCE(v.event_type, 'UNKNOWN_MOVEMENT')
          END                                              AS event_type
        , CASE
            WHEN w.previous_balance_eur IS NULL
                AND w.balance_eur >= 0
                THEN 'GENUINE'
            WHEN w.previous_balance_eur IS NULL
                AND w.balance_eur < 0
                THEN 'EXISTING_DEBT'
            ELSE COALESCE(v.funding_type, 'UNKNOWN')
          END AS funding_type
        , COALESCE(v.transaction_channel, 'UNATTRIBUTED' ) AS transaction_channel
        , CASE
            WHEN w.previous_balance_eur IS NULL
                THEN 'OPENING'
            WHEN v.transaction_id IS NOT NULL
                THEN 'MATCHED'
            WHEN a.event_timestamp IS NOT NULL
                THEN 'AMBIGUOUS'
            ELSE 'UNMATCHED'
          END                                              AS match_status
        , w.previous_balance_eur
        , COALESCE(
              w.balance_change_eur
            , w.balance_eur
          )                                                AS movement_amount_eur
        , w.balance_eur
    FROM wallet_history AS w
    LEFT JOIN valid_matches AS v
        ON w.consumer_id = v.consumer_id
        AND w.wallet_id = v.wallet_id
        AND w.event_timestamp = v.event_timestamp
    LEFT JOIN ambiguous_matches AS a
        ON w.consumer_id = a.consumer_id
        AND w.wallet_id = a.wallet_id
        AND w.event_timestamp = a.event_timestamp
)

SELECT *
FROM final