{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'episode_start_timestamp',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by = ['consumer_id', 'wallet_id'],
        contract = {'enforced': true},
        tags = ['intermediate', 'debt_attribution']
    )
}}

WITH wallet_movements AS (
    SELECT
          consumer_id
        , wallet_id
        , currency
        , event_sequence
        , event_timestamp
        , event_type
        , previous_balance_eur
        , balance_eur
    FROM {{ ref('int_wallet_movements') }}
),

-- Calculate recorded debt before and after each wallet movement.
debt_movements AS (
    SELECT
          *
        , GREATEST(
              -COALESCE(previous_balance_eur, NUMERIC '0')
            , NUMERIC '0'
          ) AS previous_debt_eur

        , GREATEST(
              -balance_eur
            , NUMERIC '0'
          ) AS recorded_debt_eur

        , LEAD(event_timestamp) OVER (
              PARTITION BY consumer_id, wallet_id
              ORDER BY event_sequence
          ) AS next_event_timestamp

    FROM wallet_movements
),

-- Identify the beginning of each negative balance episode.
debt_episode_flags AS (
    SELECT
          *
        , CASE
              WHEN recorded_debt_eur > 0
               AND previous_debt_eur = 0
              THEN 1
              ELSE 0
          END AS is_new_debt_episode

        , GREATEST(
              recorded_debt_eur - previous_debt_eur
            , NUMERIC '0'
          ) AS incremental_debt_eur

    FROM debt_movements
),

-- Assign a sequential identifier to each debt episode.
debt_episode_groups AS (
    SELECT
          *
        , SUM(is_new_debt_episode) OVER (
              PARTITION BY consumer_id, wallet_id
              ORDER BY event_sequence
              ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
          ) AS debt_episode_id

    FROM debt_episode_flags
),

-- Aggregate negative balance movements at the debt episode grain.
debt_episodes AS (
    SELECT
          consumer_id
        , wallet_id
        , currency
        , debt_episode_id
        , MIN(event_timestamp)             AS episode_start_timestamp

        , CASE
              WHEN LOGICAL_OR(next_event_timestamp IS NULL)
              THEN NULL
              ELSE MAX(next_event_timestamp)
          END                              AS episode_end_timestamp

        , LOGICAL_OR(
              previous_balance_eur IS NULL
          )                                AS is_start_truncated

        , LOGICAL_OR(
              next_event_timestamp IS NULL
          )                                AS is_ongoing

        , MAX(recorded_debt_eur)            AS peak_debt_eur

        , COUNTIF(
              event_type = 'TOP_UP_FAILURE'
          )                                AS failed_top_up_count

        , SUM(
              CASE
                  WHEN event_type = 'TOP_UP_FAILURE'
                  THEN incremental_debt_eur
                  ELSE NUMERIC '0'
              END
          )                                AS sdd_reversal_debt_eur

        , SUM(
              CASE
                  WHEN event_type != 'TOP_UP_FAILURE'
                   AND event_type != 'OPENING_BALANCE'
                  THEN incremental_debt_eur
                  ELSE NUMERIC '0'
              END
          )                                AS other_incremental_debt_eur

        , SUM(
              CASE
                  WHEN event_type = 'OPENING_BALANCE'
                  THEN recorded_debt_eur
                  ELSE NUMERIC '0'
              END
          )                                AS opening_debt_eur

        , ARRAY_AGG(
              recorded_debt_eur
              ORDER BY event_sequence DESC
              LIMIT 1
          )[OFFSET(0)]                     AS last_observed_debt_eur

    FROM debt_episode_groups

    WHERE recorded_debt_eur > 0

    GROUP BY consumer_id, wallet_id, currency, debt_episode_id
),

-- Calculate the closing outstanding debt for each episode.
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
        , peak_debt_eur
        , failed_top_up_count
        , opening_debt_eur
        , sdd_reversal_debt_eur
        , other_incremental_debt_eur

        , CASE
              WHEN is_ongoing
              THEN last_observed_debt_eur
              ELSE NUMERIC '0'
          END AS closing_debt_eur

    FROM debt_episodes
)

SELECT *
FROM final