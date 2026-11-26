{{
    config(
        materialized='table',
        partition_by={
            'field': 'episode_start_timestamp',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=[
            'consumer_id',
            'wallet_id'
        ],
        contract={'enforced': true},
        tags=['mart', 'debt_duration']
    )
}}

-- Retrieve reconstructed wallet balance history
WITH wallet_history AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , true_balance_eur
        , from_date
        , to_date
    FROM {{ ref('int_true_wallet_balance') }}
),

-- Identify the previous true wallet balance
previous_balance AS (
    SELECT
         consumer_id
        , wallet_id
        , currency
        , true_balance_eur
        , LAG(true_balance_eur) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
          ) AS previous_true_balance_eur
        , from_date
        , to_date
    FROM wallet_history
),

-- Identify the start of each consecutive negative balance period
debt_episode_flags AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , true_balance_eur
        , CASE
            WHEN true_balance_eur < 0
             AND (previous_true_balance_eur >= 0 OR previous_true_balance_eur IS NULL
             )
            THEN 1
            ELSE 0
          END AS debt_episode_start_flag
        , CASE
            WHEN true_balance_eur < 0 AND previous_true_balance_eur IS NULL
            THEN TRUE
            ELSE FALSE
          END AS is_start_truncated
        , from_date
        , to_date
    FROM previous_balance
),

-- Assign sequential identifiers to consecutive debt episodes
debt_episode_groups AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , true_balance_eur
        , SUM(debt_episode_start_flag) OVER (
            PARTITION BY consumer_id, wallet_id
            ORDER BY from_date
            ROWS BETWEEN UNBOUNDED PRECEDING
                     AND CURRENT ROW
          ) AS debt_episode_id
        , is_start_truncated
        , from_date
        , to_date
    FROM debt_episode_flags
),

-- Aggregate consecutive negative balance states into debt episodes
debt_episodes AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , debt_episode_id
        , MIN(from_date)                  AS episode_start_timestamp
        , CASE
            WHEN LOGICAL_OR(to_date IS NULL)
            THEN NULL
            ELSE MAX(to_date)
          END                             AS episode_end_timestamp
        , LOGICAL_OR(is_start_truncated)  AS is_start_truncated
        , LOGICAL_OR(to_date IS NULL)     AS is_ongoing
    FROM debt_episode_groups
    WHERE true_balance_eur < 0
    GROUP BY
          consumer_id
        , wallet_id
        , currency
        , debt_episode_id
),

-- Calculate the elapsed duration of each debt episode
final AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , debt_episode_id
        , episode_start_timestamp
        , episode_end_timestamp
        , is_start_truncated
        , is_ongoing
        , CAST(
            TIMESTAMP_DIFF(
                  COALESCE(
                      episode_end_timestamp
                    , CURRENT_TIMESTAMP()
                  )
                , episode_start_timestamp
                , MICROSECOND
            ) AS NUMERIC
          ) / 86400000000 AS duration_days
    FROM debt_episodes
)

SELECT * FROM final
