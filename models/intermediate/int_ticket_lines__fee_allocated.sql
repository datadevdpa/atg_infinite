{{ config(materialized='view') }}

/*
    Intermediate: allocate order-level booking fees down to ticket grain.

    THE PROBLEM
    -----------
    Booking fees are charged once per order. Net Ticket Revenue is reported per
    ticket, per performance, per venue. So the fee has to be pushed down to the
    ticket -- and the pushed-down amounts must add back up to exactly the fee
    that was charged. Not approximately. Exactly.

    WHY THE OBVIOUS ANSWER IS WRONG
    -------------------------------
    booking_fee_pence / ticket_count looks correct and is not. Fees are integer
    pence and party sizes are frequently 3, 6 or 7. A GBP 8.55 fee across 3
    tickets is 285p each and reconciles; across 7 tickets it is 122.14p, and
    whichever way you round, the allocated amounts no longer sum to 855p. At
    ~1.5m orders those fractions of a penny compound into a real, visible
    variance against the finance ledger, and you get to spend a week explaining
    a number that is wrong for a boring reason.

    THE FIX: LARGEST REMAINDER ALLOCATION
    -------------------------------------
    Give every ticket the floor of the fair share, compute how many pence are
    left over, then distribute those single pence one each to the first N
    tickets in a deterministic order. The allocation is exact by construction,
    and it is stable across runs because the ordering is by ticket_id rather
    than by anything non-deterministic.

    This is asserted, not assumed: tests/assert_booking_fee_allocation_is_exact.sql
    fails the build if any order's allocated fees do not sum back to the fee
    charged.
*/

with order_lines as (

    select * from {{ ref('stg_box_office__order_lines') }}

),

orders as (

    select
        order_id,
        booking_fee_pence,
        ticket_count
    from {{ ref('int_orders__enriched') }}

),

-- Deterministic position of each ticket within its order.
sequenced as (

    select
        order_lines.*,
        orders.booking_fee_pence                         as order_booking_fee_pence,
        row_number() over (
            partition by order_lines.order_id
            order by order_lines.ticket_id
        )                                                as ticket_seq,
        count(*) over (
            partition by order_lines.order_id
        )                                                as tickets_in_order

    from order_lines
    inner join orders
        on order_lines.order_id = orders.order_id

),

allocated as (

    select
        *,

        -- everyone's guaranteed share
        floor(order_booking_fee_pence / tickets_in_order)     as fee_base_pence,

        -- the pence that do not divide evenly
        order_booking_fee_pence
            - (floor(order_booking_fee_pence / tickets_in_order) * tickets_in_order)
                                                             as fee_remainder_pence

    from sequenced

),

final as (

    select
        ticket_id,
        order_id,
        performance_id,
        price_band_id,
        seat_row,
        seat_number,
        ticket_status,
        issued_at,
        issued_date,
        face_value_pence,
        discount_pence,
        ticket_price_paid_pence,
        is_complimentary,
        is_refunded,
        loaded_at,
        batch_id,
        ticket_seq,
        tickets_in_order,

        -- base share, plus one extra penny for the first `remainder` tickets
        cast(
            fee_base_pence + case when ticket_seq <= fee_remainder_pence then 1 else 0 end
            as integer
        )                                                as booking_fee_allocated_pence

    from allocated

)

select * from final
