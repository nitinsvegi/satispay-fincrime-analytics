{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'reversal_timestamp',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by = ['consumer_id', 'wallet_id'],
        contract = {'enforced': true},
        tags = ['intermediate', 'debt_attribution']
    )
}}

WITH failed_top_ups AS (
    SELECT
        top_up_id
        , consumer_id
        , wallet_id
        , amount_eur
        , risk_window_start
        , risk_window_end
    FROM {{ ref('int_failed_top_up_windows') }}
),

wallet_movements AS (
    SELECT
        consumer_id
        , wallet_id
        , currency
        , event_sequence
        , event_timestamp
        , transaction_id
        , event_type
        , funding_type
        , transaction_channel
        , match_status
        , previous_balance_eur
        , movement_amount_eur
        , balance_eur
    FROM {{ ref('int_wallet_movements') }}
),

debt_episodes AS (
    SELECT
        consumer_id
        , wallet_id
        , debt_episode_id
        , episode_start_timestamp
        , episode_end_timestamp
    FROM {{ ref('int_wallet_debt_episodes') }}
),

-- Calculate incremental recorded debt introduced by each failed reversal.
reversal_debt AS (
    SELECT
        f.consumer_id
        , f.wallet_id
        , w.currency
        , e.debt_episode_id
        , f.top_up_id                       AS failed_top_up_id
        , f.amount_eur                      AS failed_top_up_amount_eur
        , f.risk_window_start
        , f.risk_window_end                 AS reversal_timestamp

        , GREATEST(
              GREATEST(-w.balance_eur, NUMERIC '0')
              - GREATEST(-w.previous_balance_eur, NUMERIC '0')
            , NUMERIC '0'
          )                                 AS reversal_debt_eur

    FROM failed_top_ups AS f
    INNER JOIN wallet_movements AS w
        ON f.consumer_id = w.consumer_id
        AND f.wallet_id = w.wallet_id
        AND f.top_up_id = w.transaction_id
        AND f.risk_window_end = w.event_timestamp
        AND w.event_type = 'TOP_UP_FAILURE'

    INNER JOIN debt_episodes AS e
        ON w.consumer_id = e.consumer_id
        AND w.wallet_id = e.wallet_id
        AND w.event_timestamp >= e.episode_start_timestamp
        AND (
               w.event_timestamp < e.episode_end_timestamp
            OR e.episode_end_timestamp IS NULL
        )
    WHERE w.balance_eur < 0
),

-- Identify outgoing movements within each failed top-up risk window.
candidate_spending AS (
    SELECT
        w.consumer_id
        , w.wallet_id
        , w.currency
        , w.event_sequence                  AS payment_event_sequence
        , w.transaction_id                  AS payment_id
        , w.transaction_channel             AS payment_channel
        , w.event_timestamp                 AS payment_timestamp
        , w.match_status
        , ABS(w.movement_amount_eur)        AS spending_eur
        , f.top_up_id                       AS failed_top_up_id
        , f.amount_eur                      AS failed_top_up_amount_eur

    FROM wallet_movements AS w

    INNER JOIN failed_top_ups AS f
        ON w.consumer_id = f.consumer_id
        AND w.wallet_id = f.wallet_id
        AND w.event_timestamp >= f.risk_window_start
        AND w.event_timestamp < f.risk_window_end

    WHERE w.movement_amount_eur < 0
        AND w.funding_type IN ('OUTGOING', 'UNKNOWN')
),

-- Distribute spending capacity across overlapping failed top-up windows.
weighted_spending AS (
    SELECT
          *
        , spending_eur
          * SAFE_DIVIDE(
                failed_top_up_amount_eur
              , SUM(failed_top_up_amount_eur) OVER (
                    PARTITION BY consumer_id, wallet_id, payment_event_sequence
                )
            )                               AS weighted_spending_eur

    FROM candidate_spending
),

-- Calculate total candidate spending capacity for each failed top-up.
top_up_spending AS (
    SELECT
          *
        , SUM(weighted_spending_eur) OVER (
              PARTITION BY consumer_id, wallet_id, failed_top_up_id
          )                                 AS total_weighted_spending_eur

    FROM weighted_spending
),

-- Allocate incremental reversal debt proportionally across candidate spending.
debt_allocation AS (
    SELECT
        r.consumer_id
        , r.wallet_id
        , r.currency
        , r.debt_episode_id
        , r.failed_top_up_id
        , r.reversal_timestamp
        , s.payment_event_sequence
        , s.payment_id
        , s.payment_channel
        , s.payment_timestamp
        , s.match_status
        , 'SPENDING_ATTRIBUTION'            AS attribution_type
        , s.spending_eur
        , s.weighted_spending_eur

        , LEAST(
              s.weighted_spending_eur
            , r.reversal_debt_eur
              * SAFE_DIVIDE(
                    s.weighted_spending_eur
                  , s.total_weighted_spending_eur
                )
          )                                 AS attributed_debt_eur

    FROM reversal_debt AS r

    INNER JOIN top_up_spending AS s
        ON r.consumer_id = s.consumer_id
        AND r.wallet_id = s.wallet_id
        AND r.failed_top_up_id = s.failed_top_up_id
),

-- Calculate the total reversal debt attributed to spending.
allocated_debt AS (
    SELECT
        consumer_id
        , wallet_id
        , failed_top_up_id
        , SUM(attributed_debt_eur)           AS allocated_debt_eur

    FROM debt_allocation

    GROUP BY consumer_id, wallet_id, failed_top_up_id
),

-- Preserve reversal debt that cannot be explained by candidate spending.
unattributed_debt AS (
    SELECT
        r.consumer_id
        , r.wallet_id
        , r.currency
        , r.debt_episode_id
        , r.failed_top_up_id
        , r.reversal_timestamp
        , CAST(NULL AS INT64)               AS payment_event_sequence
        , CAST(NULL AS STRING)              AS payment_id
        , 'UNATTRIBUTED'                    AS payment_channel
        , CAST(NULL AS TIMESTAMP)           AS payment_timestamp
        , CAST(NULL AS STRING)              AS match_status
        , 'UNEXPLAINED_DEBT'                AS attribution_type
        , NUMERIC '0'                       AS spending_eur
        , NUMERIC '0'                       AS weighted_spending_eur

        , GREATEST(
              r.reversal_debt_eur
              - COALESCE(a.allocated_debt_eur, NUMERIC '0')
            , NUMERIC '0'
          )                                 AS attributed_debt_eur

    FROM reversal_debt AS r

    LEFT JOIN allocated_debt AS a
        ON r.consumer_id = a.consumer_id
        AND r.wallet_id = a.wallet_id
        AND r.failed_top_up_id = a.failed_top_up_id
),

final AS (
    SELECT *
    FROM debt_allocation

    UNION ALL

    SELECT *
    FROM unattributed_debt
)

SELECT *
FROM final
WHERE attributed_debt_eur > 0