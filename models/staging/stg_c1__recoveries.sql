{{
    config(
        materialized='view',
        tags=['staging', 'challenge_1', 'recoveries']
    )
}}

WITH raw AS (
    SELECT *
    FROM {{ source('fincrime', 'c1_recoveries') }}
),

cleaned AS (
    SELECT
        NULLIF(TRIM(top_up_id), '')               AS top_up_id
        , NULLIF(TRIM(consumer_id), '')           AS consumer_id
        , CAST(amount_unit AS NUMERIC) / 100      AS amount_eur
        , UPPER(NULLIF(TRIM(status), ''))         AS status
        , top_up_request_date                     AS top_up_request_date
        , top_up_done_date                        AS top_up_done_date
        , top_up_failure_date                     AS top_up_failure_date
        , UPPER(NULLIF(TRIM(sdd_status), ''))     AS sdd_status
        , max_returnable_date                     AS max_returnable_date
        , NULLIF(TRIM(r_message_code), '')        AS r_message_code
        , NULLIF(TRIM(r_message_reason), '')      AS r_message_reason
    FROM raw
)

SELECT *
FROM cleaned