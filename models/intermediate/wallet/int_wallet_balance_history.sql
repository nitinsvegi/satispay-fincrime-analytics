{{
    config(
        materialized='table',
        partition_by={
            'field': 'from_date',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=[
            'source_dataset',
            'consumer_id',
            'wallet_id'
        ],
        contract={'enforced': true},
        tags=['intermediate', 'wallet_balance_history']
    )
}}


-- Combine standardized wallet history from both challenges
WITH combined_wallet_history AS (
    SELECT
        'challenge_1' AS source_dataset
        , consumer_id
        , wallet_id
        , currency
        , balance_eur
        , from_date
        , to_date
    FROM {{ ref('stg_c1__wallet_balance_history') }}

    UNION ALL

    SELECT
        'challenge_2' AS source_dataset
        , consumer_id
        , wallet_id
        , currency
        , balance_eur
        , from_date
        , to_date
    FROM {{ ref('stg_c2__wallet_history') }}
),

-- Retrieve the previous balance within each wallet history
previous_balance AS (
    SELECT
        source_dataset
        , consumer_id
        , wallet_id
        , currency
        , balance_eur
        , LAG(balance_eur) OVER (
            PARTITION BY source_dataset, consumer_id, wallet_id
            ORDER BY from_date
          ) AS previous_balance_eur
        , from_date
        , to_date
    FROM combined_wallet_history
),

-- Calculate the balance movement between consecutive states
final AS (
    SELECT
        source_dataset
        , consumer_id
        , wallet_id
        , currency
        , balance_eur
        , previous_balance_eur
        , balance_eur - previous_balance_eur AS balance_change_eur
        , from_date
        , to_date
    FROM previous_balance
)

SELECT * FROM final