{{ config(materialized='view') }}

/*
    Intermediate: refunds aggregated to ticket grain.

    WHY AGGREGATE AT ALL, when refunds "should" be one per ticket?

    Because they are not. A ticket can be partially refunded and then topped up
    with a goodwill payment, producing two refund rows against one ticket. If
    you join bo_refunds straight onto the ticket fact you fan the fact out, the
    ticket's face value gets counted twice, and gross revenue goes UP when a
    customer asks for money back. That is the single most common way a
    ticketing revenue model goes wrong, and it is invisible in aggregate until
    somebody reconciles to the finance ledger.

    Collapsing to one row per ticket here makes the downstream join provably
    one-to-one, which is then asserted by a uniqueness test on the fact.
*/

with refunds as (

    select * from {{ ref('stg_box_office__refunds') }}

),

aggregated as (

    select
        ticket_id,

        sum(refund_amount_pence)                         as refund_amount_pence,
        count(*)                                         as refund_count,
        min(refunded_at)                                 as first_refunded_at,
        max(refunded_at)                                 as last_refunded_at,
        max(loaded_at)                                   as refund_loaded_at,

        -- Where a ticket has several refunds for different reasons, the
        -- cancellation reason dominates: if we cancelled the show, that is the
        -- reason the money went back, whatever else happened afterwards.
        max(case when is_cancellation_refund then 1 else 0 end) = 1
                                                         as is_cancellation_refund,
        min(refund_reason)                               as primary_refund_reason

    from refunds
    group by ticket_id

)

select * from aggregated
