{{
    config(
        materialized='table',
        partition_by={
            'field': 'from_date',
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

-- Retrieve historical wallet balance states for Challenge 1
WITH wallet_history AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , balance_eur AS recorded_balance_eur
        , from_date
        , to_date
    FROM {{ ref('int_wallet_balance_history') }}
    WHERE source_dataset = 'challenge_1'
),

-- Retrieve validated failed recovery windows
failed_recovery_windows AS (
    SELECT
        consumer_id
        , wallet_id
        , amount_eur
        , recovery_window_start
        , recovery_window_end
    FROM {{ ref('int_failed_recovery_windows') }}
),

-- Convert failed recovery windows into signed adjustment events
recovery_adjustment_events AS (
    SELECT
        consumer_id
        , wallet_id
        , recovery_window_start AS event_timestamp
        , amount_eur            AS adjustment_change_eur
        , 1                     AS adjustment_count_change
    FROM failed_recovery_windows

    UNION ALL

    SELECT
        consumer_id
        , wallet_id
        , recovery_window_end   AS event_timestamp
        , -amount_eur           AS adjustment_change_eur
        , -1                    AS adjustment_count_change
    FROM failed_recovery_windows
),

-- Associate adjustment events with their effective wallet balance states
wallet_adjustments AS (
    SELECT
        w.consumer_id
        , w.wallet_id
        , w.currency
        , w.recorded_balance_eur
        , COALESCE(r.adjustment_change_eur, 0)    AS adjustment_change_eur
        , COALESCE(r.adjustment_count_change, 0)  AS adjustment_count_change
        , w.from_date
        , w.to_date
    FROM wallet_history AS w
    LEFT JOIN recovery_adjustment_events AS r
        ON  w.consumer_id = r.consumer_id
        AND w.wallet_id   = r.wallet_id
        AND w.from_date   = r.event_timestamp
),

-- Calculate the cumulative amount and count of active failed recoveries
cumulative_adjustments AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , recorded_balance_eur
        , SUM(adjustment_count_change) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
            ROWS BETWEEN UNBOUNDED PRECEDING
                     AND CURRENT ROW
          ) AS active_failed_recovery_count
        , SUM(adjustment_change_eur) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
            ROWS BETWEEN UNBOUNDED PRECEDING
                     AND CURRENT ROW
          ) AS active_failed_recovery_amount_eur
        , from_date
        , to_date
    FROM wallet_adjustments
),

-- Reconstruct the true wallet balance by removing active failed recovery credits
final AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , recorded_balance_eur
        , active_failed_recovery_count
        , active_failed_recovery_amount_eur
        , recorded_balance_eur
            - active_failed_recovery_amount_eur AS true_balance_eur
        , from_date
        , to_date
    FROM cumulative_adjustments
)

SELECT * FROM final