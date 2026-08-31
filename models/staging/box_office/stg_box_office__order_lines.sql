{{ config(materialized='view') }}

/*
    Staging: box office order lines -- one row per ticket.

    This is the highest-volume feed in the platform (~4m rows) and the one with
    the most defects. Two are handled here:

      1. DUPLICATE DELIVERY. The source is at-least-once. Roughly 1.5% of
         tickets arrive twice, distinguishable only by a later _loaded_at.
         Deduplicated on ticket_id, keeping the latest delivery -- the later
         copy is the source's own correction, so "latest wins" is not just
         convenient, it is correct.

      2. ZERO-VALUE TICKETS. Comps, house seats and press tickets are recorded
         at a face value of zero. They are real bums on seats and must count
         towards occupancy, but they must NOT drag down an average ticket
         price. Flagged here so downstream models can make that distinction
         deliberately rather than by accident.
*/

with source as (

    {{ deduplicate(
        relation=source('box_office', 'bo_order_lines'),
        partition_by='ticket_id',
        order_by='_loaded_at desc, _batch_id desc'
    ) }}

),

renamed as (

    select
        -- keys ------------------------------------------------------------
        ticket_id,
        order_id,
        performance_id,
        price_band_id,

        -- attributes -------------------------------------------------------
        upper(trim(seat_row))                            as seat_row,
        cast(seat_number as integer)                     as seat_number,
        lower(trim(ticket_status))                       as ticket_status,
        cast(issued_ts as timestamp_ntz)                 as issued_at,
        cast(issued_ts as date)                          as issued_date,

        -- measures (kept in integer pence; converted once, in the mart) -----
        cast(face_value_pence as integer)                as face_value_pence,
        cast(discount_pence as integer)                  as discount_pence,
        cast(face_value_pence as integer)
            - cast(discount_pence as integer)            as ticket_price_paid_pence,

        -- derived flags ----------------------------------------------------
        face_value_pence = 0                             as is_complimentary,
        ticket_status = 'refunded'                       as is_refunded,

        -- ingestion metadata -----------------------------------------------
        cast(_loaded_at as timestamp_ntz)                as loaded_at,
        _batch_id                                        as batch_id

    from source

)

select * from renamed
