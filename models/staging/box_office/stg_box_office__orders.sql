{{ config(materialized='view') }}

/*
    Staging: box office orders (basket header).

    Staging does four things and nothing else -- rename, recast, dedupe, and
    make implicit business rules explicit. No joins, no aggregation, no
    business logic that a second person would need context to review.
*/

with source as (

    {{ deduplicate(
        relation=source('box_office', 'bo_orders'),
        partition_by='order_id',
        order_by='_loaded_at desc, _batch_id desc'
    ) }}

),

renamed as (

    select
        -- keys ------------------------------------------------------------
        order_id,
        performance_id,
        nullif(trim(customer_id), '')                    as customer_id,
        nullif(trim(agent_id), '')                       as agent_id,
        nullif(trim(promo_code), '')                     as promo_code,

        -- timestamps -------------------------------------------------------
        cast(order_ts as timestamp_ntz)                  as ordered_at,
        cast(order_ts as date)                           as order_date,

        -- attributes -------------------------------------------------------
        lower(trim(channel))                             as sales_channel,
        lower(trim(payment_method))                      as payment_method,
        lower(trim(order_status))                        as order_status,
        upper(trim(currency_code))                       as currency_code,
        cast(ticket_count as integer)                    as ticket_count,

        -- measures ---------------------------------------------------------
        cast(booking_fee_pence as integer)               as booking_fee_pence,

        -- derived flags ----------------------------------------------------
        -- Made explicit here so that every downstream model applies the same
        -- definition of "this order counts". A cancelled order still exists in
        -- the source and still has ticket lines attached to it.
        order_status = 'confirmed'                       as is_confirmed,
        agent_id is not null                             as is_agent_sale,

        -- ingestion metadata -------------------------------------------------
        cast(_loaded_at as timestamp_ntz)                as loaded_at,
        _batch_id                                        as batch_id

    from source

)

select * from renamed
