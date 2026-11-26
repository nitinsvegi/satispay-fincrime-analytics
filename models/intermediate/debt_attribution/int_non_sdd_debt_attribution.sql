{{ config(
    materialized = 'table',
    partition_by = {
        'field': 'event_timestamp',
        'data_type': 'timestamp',
        'granularity': 'day'
    },
    cluster_by = ['consumer_id', 'wallet_id'],
    contract = {'enforced': true},
    tags = ['intermediate', 'debt_attribution']
) }}

-- Retrieve reconciled wallet movements
WITH wallet_movements AS (
    SELECT
    consumer_id
      , wallet_id
      , currency
      , event_sequence
      , event_timestamp
      , transaction_id
      , event_type
      , transaction_channel
      , match_status
      , previous_balance_eur
      , movement_amount_eur
      , balance_eur
    FROM {{ ref('int_wallet_movements') }}
)

-- Retrieve recorded wallet debt episodes
, debt_episodes AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , episode_start_timestamp
      , episode_end_timestamp
    FROM {{ ref('int_wallet_debt_episodes') }}
)

-- Calculate incremental debt introduced by non-SDD movements
, non_sdd_debt_movements AS (
    SELECT
        *
      , GREATEST(
            GREATEST(-balance_eur, NUMERIC '0')
            - GREATEST(-previous_balance_eur, NUMERIC '0')
          , NUMERIC '0'
        ) AS incremental_debt_eur
    FROM wallet_movements
    WHERE event_type NOT IN (
        'TOP_UP_FAILURE'
      , 'OPENING_BALANCE'
    )
      AND balance_eur < 0
      AND movement_amount_eur < 0
)

-- Associate debt-increasing movements with their respective episodes
, final AS (
    SELECT
        w.consumer_id
      , w.wallet_id
      , w.currency
      , e.debt_episode_id
      , w.event_sequence
      , w.event_timestamp
      , w.transaction_id
      , w.event_type

      , CASE
            WHEN w.event_type = 'PAYMENT'
             AND w.match_status = 'MATCHED'
            THEN w.transaction_channel
            ELSE 'UNATTRIBUTED'
        END                                 AS payment_channel

      , w.match_status

      , CASE
            WHEN w.event_type = 'PAYMENT'
             AND w.match_status = 'MATCHED'
            THEN 'DIRECT_ATTRIBUTION'
            ELSE 'UNEXPLAINED_DEBT'
        END                                 AS attribution_type

      , w.movement_amount_eur
      , w.incremental_debt_eur              AS attributed_debt_eur

    FROM non_sdd_debt_movements AS w
    INNER JOIN debt_episodes AS e
        ON  w.consumer_id = e.consumer_id
        AND w.wallet_id = e.wallet_id
        AND w.event_timestamp >= e.episode_start_timestamp
        AND (
               w.event_timestamp < e.episode_end_timestamp
            OR e.episode_end_timestamp IS NULL
        )
    WHERE w.incremental_debt_eur > 0
)

SELECT * FROM final