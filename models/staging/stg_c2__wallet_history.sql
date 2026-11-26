{{
    config(
        materialized='view',
        tags=['staging', 'challenge_2', 'wallet_history']
    )
}}

WITH raw AS (
    SELECT *
    FROM {{ source('fincrime', 'c2_wallet_history') }}
),

cleaned AS (
    SELECT
        NULLIF(TRIM(consumer_id), '')           AS consumer_id
        , NULLIF(TRIM(wallet_id), '')           AS wallet_id
        , CAST(balance_eur AS NUMERIC)          AS balance_eur
        , 'EUR'                                 AS currency
        , from_date                             AS from_date
        , to_date                               AS to_date
    FROM raw
)

SELECT *
FROM cleaned