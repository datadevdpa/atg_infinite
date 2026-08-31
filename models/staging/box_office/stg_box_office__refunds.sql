{{ config(materialized='view') }}

/*
    Staging: refunds.

    Refunds are the reason this platform cannot be built on event-time
    partitioning alone. A refund for a January ticket can land in March. If the
    incremental fact were filtered on the sale date, that refund would never be
    picked up and revenue would be permanently overstated for a closed period.

    Note the grain: a ticket CAN be refunded more than once in the source
    (partial refunds, then a goodwill top-up). Refunds are therefore aggregated
    to ticket level downstream rather than assumed to be one-to-one.
*/

with source as (

    {{ deduplicate(
        relation=source('box_office', 'bo_refunds'),
        partition_by='refund_id',
        order_by='_loaded_at desc'
    ) }}

),

renamed as (

    select
        refund_id,
        ticket_id,
        order_id,

        cast(refund_ts as timestamp_ntz)                 as refunded_at,
        cast(refund_ts as date)                          as refund_date,
        lower(trim(refund_reason))                       as refund_reason,

        cast(refund_amount_pence as integer)             as refund_amount_pence,

        -- A refund caused by us cancelling the show is a fundamentally
        -- different commercial event from a customer changing their mind.
        -- The business treats them differently, so the model does too.
        refund_reason = 'performance_cancelled'          as is_cancellation_refund,

        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
