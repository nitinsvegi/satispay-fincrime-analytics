{{
    config(
        materialized='table',
        partition_by={
            'field': 'recovery_window_start',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=[
            'consumer_id',
            'wallet_id'
        ],
        contract={'enforced': true},
        tags=['intermediate', 'debt_duration']
    )
}}

-- Identify failed recoveries that were provisionally credited
WITH failed_recoveries AS (
    SELECT
        top_up_id
        , consumer_id
        , amount_eur
        , status
        , sdd_status
        , top_up_done_date
        , top_up_failure_date
    FROM {{ ref('stg_c1__recoveries') }}
    WHERE (
           status = 'FAILED'
        OR sdd_status = 'FAILED'
    )
      AND top_up_done_date IS NOT NULL
),

-- Retrieve wallet balance movements for Challenge 1
wallet_history AS (
    SELECT
        consumer_id
        , wallet_id
        , balance_change_eur
        , from_date
    FROM {{ ref('int_wallet_balance_history') }}
    WHERE source_dataset = 'challenge_1'
),

-- Match provisional recovery credits to positive wallet movements
credit_matches AS (
    SELECT
        r.top_up_id
        , COUNT(w.from_date)                AS credit_match_count
        , MIN(w.wallet_id)                  AS credit_wallet_id
        , MIN(w.from_date)                  AS credit_effective_timestamp
    FROM failed_recoveries AS r
    LEFT JOIN wallet_history AS w
        ON  r.consumer_id = w.consumer_id
        AND r.amount_eur = w.balance_change_eur
        AND ABS(
            TIMESTAMP_DIFF(
                  w.from_date
                , r.top_up_done_date
                , MICROSECOND
            )
        ) <= 1000000
    GROUP BY
        r.top_up_id
),

-- Match failed recovery reversals to negative wallet movements
reversal_matches AS (
    SELECT
        r.top_up_id
        , COUNT(w.from_date)                AS reversal_match_count
        , MIN(w.wallet_id)                  AS reversal_wallet_id
        , MIN(w.from_date)                  AS reversal_effective_timestamp
    FROM failed_recoveries AS r
    LEFT JOIN wallet_history AS w
        ON  r.consumer_id                   = w.consumer_id
        AND -r.amount_eur                   = w.balance_change_eur
        AND ABS(
            TIMESTAMP_DIFF(
                  w.from_date
                , r.top_up_failure_date
                , MICROSECOND
            )
        ) <= 1000000
    GROUP BY
        r.top_up_id
),

-- Establish effective recovery windows using unique wallet matches
final AS (
    SELECT
        r.top_up_id
        , r.consumer_id
        , CASE
            WHEN c.credit_match_count = 1
             AND f.reversal_match_count = 1
             AND c.credit_wallet_id = f.reversal_wallet_id
            THEN c.credit_wallet_id
          END                               AS wallet_id
        , r.amount_eur
        , r.status
        , r.sdd_status
        , r.top_up_done_date
        , r.top_up_failure_date
        , CASE
            WHEN c.credit_match_count = 1
            THEN c.credit_effective_timestamp
          END                               AS recovery_window_start
        , CASE
            WHEN f.reversal_match_count = 1
            THEN f.reversal_effective_timestamp
          END                               AS recovery_window_end
        , c.credit_match_count
        , f.reversal_match_count
    FROM failed_recoveries AS r
    LEFT JOIN credit_matches AS c
        ON r.top_up_id = c.top_up_id
    LEFT JOIN reversal_matches AS f
        ON r.top_up_id = f.top_up_id
)

SELECT * FROM final