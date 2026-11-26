{{
    config(
        materialized='table',
        partition_by={
            'field': 'risk_window_start',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=[
            'consumer_id',
            'wallet_id'
        ],
        contract={'enforced': true},
        tags=['intermediate', 'debt_attribution']
    )
}}

-- Identify SDD-funded top-ups credited to the wallet that subsequently failed
WITH failed_top_ups AS (
    SELECT
        top_up_id
        , consumer_id
        , amount_eur
        , type
        , source_type
        , destination_type
        , status
        , sdd_status
        , top_up_done_date
        , top_up_failure_date
    FROM {{ ref('stg_c2__top_ups') }}
    WHERE source_type = 'IBAN'
      AND destination_type = 'WALLET'
      AND (
             status = 'FAILED'
          OR sdd_status = 'FAILED'
      )
      AND top_up_done_date IS NOT NULL
),

-- Retrieve wallet balance movements for Challenge 2
wallet_history AS (
    SELECT
          consumer_id
        , wallet_id
        , balance_change_eur
        , from_date
    FROM {{ ref('int_wallet_balance_history') }}
    WHERE source_dataset = 'challenge_2'
),

-- Match failed top-up credits to their effective wallet movements
credit_matches AS (
    SELECT
          t.top_up_id
        , COUNT(w.from_date) AS credit_match_count
        , MIN(w.wallet_id)   AS credit_wallet_id
        , MIN(w.from_date)   AS credit_timestamp
    FROM failed_top_ups AS t
    LEFT JOIN wallet_history AS w
        ON t.consumer_id = w.consumer_id
        AND t.amount_eur = w.balance_change_eur
        AND ABS(
            TIMESTAMP_DIFF(
                  w.from_date
                , t.top_up_done_date
                , MICROSECOND
            )
        ) <= 1000000
    GROUP BY
        t.top_up_id
),

-- Match failed top-up reversals to their effective wallet movements
reversal_matches AS (
    SELECT
          t.top_up_id
        , COUNT(w.from_date) AS reversal_match_count
        , MIN(w.wallet_id)   AS reversal_wallet_id
        , MIN(w.from_date)   AS reversal_timestamp
    FROM failed_top_ups AS t
    LEFT JOIN wallet_history AS w
        ON t.consumer_id  = w.consumer_id
        AND -t.amount_eur = w.balance_change_eur
        AND ABS(
            TIMESTAMP_DIFF(
                  w.from_date
                , t.top_up_failure_date
                , MICROSECOND
            )
        ) <= 1000000
    GROUP BY
        t.top_up_id
),

-- Establish validated wallet-effective risk windows
final AS (
    SELECT
          t.top_up_id
        , t.consumer_id
        , CASE
            WHEN c.credit_match_count = 1
             AND r.reversal_match_count = 1
             AND c.credit_wallet_id = r.reversal_wallet_id
            THEN c.credit_wallet_id
          END AS wallet_id
        , t.amount_eur
        , t.type
        , t.source_type
        , t.destination_type
        , t.status
        , t.sdd_status
        , t.top_up_done_date
        , t.top_up_failure_date
        , CASE
            WHEN c.credit_match_count = 1
            THEN c.credit_timestamp
          END AS risk_window_start
        , CASE
            WHEN r.reversal_match_count = 1
            THEN r.reversal_timestamp
          END AS risk_window_end
        , c.credit_match_count
        , r.reversal_match_count
    FROM failed_top_ups AS t
    LEFT JOIN credit_matches AS c
        ON t.top_up_id = c.top_up_id
    LEFT JOIN reversal_matches AS r
        ON t.top_up_id = r.top_up_id
)

SELECT * FROM final