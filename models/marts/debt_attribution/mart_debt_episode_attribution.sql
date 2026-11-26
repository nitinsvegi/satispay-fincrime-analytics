{{ config(
    materialized = 'table',
    partition_by = {
        'field': 'episode_start_timestamp',
        'data_type': 'timestamp',
        'granularity': 'day'
    },
    cluster_by = ['consumer_id', 'wallet_id'],
    contract = {'enforced': true},
    tags = ['mart', 'debt_attribution']
) }}

-- Retrieve recorded wallet debt episodes
WITH debt_episodes AS (
    SELECT *
    FROM {{ ref('int_wallet_debt_episodes') }}
)

-- Retrieve estimated spending attribution for failed SDD top-ups
, sdd_attribution AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , payment_channel
      , attributed_debt_eur
    FROM {{ ref('int_sdd_debt_spending_attribution') }}
)

-- Retrieve direct attribution for non-SDD debt
, non_sdd_attribution AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , payment_channel
      , attributed_debt_eur
    FROM {{ ref('int_non_sdd_debt_attribution') }}

)

-- Combine SDD and non-SDD debt attribution
, combined_attribution AS (
    SELECT * FROM sdd_attribution

    UNION ALL

    SELECT * FROM non_sdd_attribution
)

-- Aggregate attributed debt by episode and payment channel
, episode_attribution AS (
    SELECT
        consumer_id
      , wallet_id
      , debt_episode_id
      , SUM(
            CASE
                WHEN payment_channel = 'TO_BUSINESS'
                THEN attributed_debt_eur
                ELSE NUMERIC '0'
            END
        ) AS merchant_debt_eur
      , SUM(
            CASE
                WHEN payment_channel = 'TO_CONSUMER'
                THEN attributed_debt_eur
                ELSE NUMERIC '0'
            END
        ) AS p2p_debt_eur
      , SUM(
            CASE
                WHEN payment_channel = 'SAVING_DEPOSIT'
                THEN attributed_debt_eur
                ELSE NUMERIC '0'
            END
        ) AS savings_debt_eur
      , SUM(
            CASE
                WHEN payment_channel NOT IN (
                    'TO_BUSINESS'
                  , 'TO_CONSUMER'
                  , 'SAVING_DEPOSIT'
                  , 'UNATTRIBUTED'
                )
                THEN attributed_debt_eur
                ELSE NUMERIC '0'
            END
        ) AS other_channel_debt_eur
      , SUM(
            CASE
                WHEN payment_channel = 'UNATTRIBUTED'
                  OR payment_channel IS NULL
                THEN attributed_debt_eur
                ELSE NUMERIC '0'
            END
        ) AS unattributed_debt_eur
      , SUM(attributed_debt_eur) AS total_allocated_debt_eur
    FROM combined_attribution
    GROUP BY consumer_id, wallet_id, debt_episode_id

)

-- Combine debt episode metrics with payment channel attribution
, final AS (

    SELECT
        e.consumer_id
      , e.wallet_id
      , e.currency
      , e.debt_episode_id
      , e.episode_start_timestamp
      , e.episode_end_timestamp
      , e.is_start_truncated
      , e.is_ongoing
      , e.failed_top_up_count
      , e.peak_debt_eur
      , e.opening_debt_eur
      , e.sdd_reversal_debt_eur
      , e.other_incremental_debt_eur

      , e.opening_debt_eur
        + e.sdd_reversal_debt_eur
        + e.other_incremental_debt_eur       AS gross_debt_eur

      , COALESCE(
            a.merchant_debt_eur
          , NUMERIC '0'
        )                                    AS merchant_debt_eur

      , COALESCE(
            a.p2p_debt_eur
          , NUMERIC '0'
        )                                    AS p2p_debt_eur

      , COALESCE(
            a.savings_debt_eur
          , NUMERIC '0'
        )                                    AS savings_debt_eur

      , COALESCE(
            a.other_channel_debt_eur
          , NUMERIC '0'
        )                                    AS other_channel_debt_eur

      , COALESCE(
            a.unattributed_debt_eur
          , NUMERIC '0'
        )                                    AS unattributed_debt_eur

      , COALESCE(
            a.total_allocated_debt_eur
          , NUMERIC '0'
        )                                    AS total_allocated_debt_eur

      , e.closing_debt_eur

    FROM debt_episodes AS e
    LEFT JOIN episode_attribution AS a
        ON  e.consumer_id = a.consumer_id
        AND e.wallet_id = a.wallet_id
        AND e.debt_episode_id = a.debt_episode_id
)

SELECT * FROM final