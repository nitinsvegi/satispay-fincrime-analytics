{{
    config(
        materialized='view',
        tags=['staging', 'challenge_2', 'top_ups']
    )
}}

WITH raw AS (
    SELECT *
    FROM {{ source('fincrime', 'c2_top_ups') }}
),

cleaned AS (
    SELECT
        NULLIF(TRIM(consumer_id), '')                AS consumer_id
        , NULLIF(TRIM(top_up_id), '')                AS top_up_id
        , UPPER(NULLIF(TRIM(type), ''))              AS type
        , UPPER(NULLIF(TRIM(status), ''))            AS status
        , UPPER(NULLIF(TRIM(status_detail), ''))     AS status_detail
        , UPPER(NULLIF(TRIM(source_type), ''))       AS source_type
        , UPPER(NULLIF(TRIM(destination_type), ''))  AS destination_type
        , CAST(amount_eur AS NUMERIC)                AS amount_eur
        , top_up_request_date                        AS top_up_request_date
        , top_up_done_date                           AS top_up_done_date
        , top_up_failure_date                        AS top_up_failure_date
        , UPPER(NULLIF(TRIM(sdd_status), ''))        AS sdd_status
        , sdd_execution_date                         AS sdd_execution_date
        , sdd_settlement_date                        AS sdd_settlement_date
        , sdd_max_returnable_date                    AS sdd_max_returnable_date
        , NULLIF(TRIM(r_message_code), '')           AS r_message_code
        , NULLIF(TRIM(r_message_reason), '')         AS r_message_reason
        , r_message_clearing_date                    AS r_message_clearing_date
    FROM raw
)

SELECT *
FROM cleaned