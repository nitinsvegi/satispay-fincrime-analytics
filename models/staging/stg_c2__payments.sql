{{
    config(
        materialized='view',
        tags=['staging', 'challenge_2', 'payments']
    )
}}

WITH raw AS (
    SELECT *
    FROM {{ source('fincrime', 'c2_payments') }}
),

cleaned AS (
    SELECT
        NULLIF(TRIM(payment_id), '')               AS payment_id
        , UPPER(NULLIF(TRIM(type), ''))            AS type
        , NULLIF(TRIM(sender_id), '')              AS sender_id
        , UPPER(NULLIF(TRIM(sender_type), ''))     AS sender_type
        , NULLIF(TRIM(receiver_id), '')            AS receiver_id
        , CAST(total_amount_eur AS NUMERIC)        AS total_amount_eur
        , created_date                             AS created_date
    FROM raw
)

SELECT *
FROM cleaned