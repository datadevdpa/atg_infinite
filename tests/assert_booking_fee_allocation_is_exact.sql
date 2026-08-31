/*
    Booking fees pushed down to ticket grain must sum back to the fee that was
    actually charged on the order. Exactly -- not to within a penny.

    This is the assertion that makes the largest-remainder allocation in
    int_ticket_lines__fee_allocated trustworthy. Without it, "the allocation is
    penny-exact" is a claim in a comment. With it, it is a property the build
    enforces on ~1.5 million orders every single run.
*/

with allocated as (

    select
        order_id,
        sum(booking_fee_allocated_pence) as allocated_pence
    from {{ ref('int_ticket_lines__fee_allocated') }}
    group by order_id

),

charged as (

    select
        order_id,
        booking_fee_pence as charged_pence
    from {{ ref('int_orders__enriched') }}

)

select
    charged.order_id,
    charged.charged_pence,
    allocated.allocated_pence,
    allocated.allocated_pence - charged.charged_pence as variance_pence

from charged
inner join allocated
    on charged.order_id = allocated.order_id
where allocated.allocated_pence != charged.charged_pence
