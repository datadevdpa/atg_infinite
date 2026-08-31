{{ config(severity='warn', store_failures=true, schema='dq_failures') }}

/*
    A refund larger than the amount the customer actually paid.

    SEVERITY: WARN, deliberately. This is worth arguing about, so here is the
    argument.

    These rows are real. They come from goodwill gestures, from a partial
    refund followed by a full one, and occasionally from a genuine box office
    error. They represent a handful of orders out of ~1.5 million, and they do
    not indicate the pipeline is broken -- they indicate the BUSINESS did
    something unusual.

    Failing the build on this would mean the entire estate stops reporting
    last night's takings because a duty manager refunded someone GBP 12 too
    much in Sunderland. That trains people to ignore alerts, which is worse
    than having no alert at all.

    So: warn, and store_failures. The offending rows land in a dq_failures
    table that finance can query and work through, the pipeline keeps running,
    and the exception stays visible instead of being silently swallowed.

    The rule I apply generally: ERROR when the pipeline cannot be trusted;
    WARN when the pipeline is fine and the world is messy.
*/

select
    ticket_id,
    order_id,
    ticket_price_paid_pence,
    booking_fee_allocated_pence,
    refund_amount_pence,
    refund_amount_pence - (ticket_price_paid_pence + booking_fee_allocated_pence)
                                                     as over_refund_pence,
    primary_refund_reason

from {{ ref('int_ticket_revenue__components') }}
where refund_amount_pence > ticket_price_paid_pence + booking_fee_allocated_pence
