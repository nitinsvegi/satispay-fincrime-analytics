{{
    config(
        materialized='view',
        tags=['staging', 'challenge_1', 'wallet_balance_history']
    )
}}

WITH raw AS (
    SELECT *
    FROM {{ source('fincrime', 'c1_wallet_balance_history') }}
),

cleaned AS (
    SELECT
        NULLIF(TRIM(consumer_id), '')             AS consumer_id
        , NULLIF(TRIM(wallet_id), '')             AS wallet_id
        , CAST(amount_unit AS NUMERIC) / 100      AS balance_eur
        , UPPER(NULLIF(TRIM(currency), ''))       AS currency
        , from_date
        , to_date
    FROM raw
)

SELECT *
FROM cleaned