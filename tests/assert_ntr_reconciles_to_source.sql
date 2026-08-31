/*
    ==========================================================================
    THE RECONCILIATION TEST.

    If only one test in this project survived, it would be this one.

    Everything else in the suite checks a property of the pipeline -- keys are
    unique, references resolve, values sit in range. Those catch mechanical
    faults. None of them would catch the pipeline being internally consistent
    and collectively wrong: a join that quietly drops 2% of tickets, a filter
    that excludes a channel, a refund that gets counted twice. Every individual
    test still passes. The number is still wrong.

    So this test does not look at the pipeline at all. It goes back to the RAW
    source tables, recomputes Net Ticket Revenue from first principles by a
    deliberately different route, and compares the two totals. It is the same
    thing a finance controller does when they tie the warehouse back to the
    ledger -- automated, and run on every build.

    Tolerance is ONE PENNY, to absorb nothing more than the rounding of agent
    commission. Not one percent. Not "close enough". If revenue and its
    independent recomputation disagree by more than a penny, the build fails
    and nobody publishes a number until it is understood.
    ==========================================================================
*/

with source_orders as (

    -- Dedup exactly as staging does, because the duplicates are a property of
    -- the source and not of our modelling.
    select
        order_id,
        booking_fee_pence,
        order_status,
        agent_id
    from {{ source('box_office', 'bo_orders') }}
    qualify row_number() over (partition by order_id order by _loaded_at desc, _batch_id desc) = 1

),

source_lines as (

    select
        ticket_id,
        order_id,
        face_value_pence,
        discount_pence
    from {{ source('box_office', 'bo_order_lines') }}
    qualify row_number() over (partition by ticket_id order by _loaded_at desc, _batch_id desc) = 1

),

source_refunds as (

    select
        ticket_id,
        sum(refund_amount_pence) as refund_amount_pence
    from (
        select ticket_id, refund_id, refund_amount_pence
        from {{ source('box_office', 'bo_refunds') }}
        qualify row_number() over (partition by refund_id order by _loaded_at desc) = 1
    )
    group by ticket_id

),

source_agents as (

    select agent_id, commission_rate
    from {{ source('catalogue', 'cat_sales_agents') }}

),

/*
    Recompute from raw, at ORDER grain rather than ticket grain. Aggregating
    the booking fee at order level side-steps the per-ticket allocation
    entirely -- which is the point. If the allocation logic were wrong, this
    route would not repeat the mistake, it would expose it.
*/
recomputed as (

    select
        sum(
            case
                when o.order_status = 'confirmed'
                then l.face_value_pence - l.discount_pence
                else 0
            end
        )                                                     as ticket_paid_pence,

        sum(
            case
                when o.order_status = 'confirmed'
                then coalesce(r.refund_amount_pence, 0)
                else 0
            end
        )                                                     as refunds_pence

    from source_lines as l
    inner join source_orders as o
        on l.order_id = o.order_id
    left join source_refunds as r
        on l.ticket_id = r.ticket_id

),

recomputed_fees as (

    -- Booking fee summed once per ORDER, from the header, never allocated.
    select
        sum(case when o.order_status = 'confirmed' then o.booking_fee_pence else 0 end)
                                                              as booking_fee_pence
    from source_orders as o
    where exists (select 1 from source_lines as l where l.order_id = o.order_id)

),

recomputed_commission as (

    select
        sum(
            case
                when o.order_status = 'confirmed'
                then round(
                    (l.face_value_pence - l.discount_pence + fee.fee_per_ticket)
                    * coalesce(a.commission_rate, 0)
                )
                else 0
            end
        )                                                     as commission_pence

    from source_lines as l
    inner join source_orders as o
        on l.order_id = o.order_id
    left join source_agents as a
        on o.agent_id = a.agent_id
    inner join (
        -- the per-ticket fee, reconstructed by the same largest-remainder
        -- rule; commission depends on it, so it cannot be avoided here
        select
            ticket_id,
            floor(booking_fee_pence / tickets_in_order)
                + case
                    when ticket_seq <= booking_fee_pence
                        - floor(booking_fee_pence / tickets_in_order) * tickets_in_order
                    then 1 else 0
                  end                                         as fee_per_ticket
        from (
            select
                l2.ticket_id,
                o2.booking_fee_pence,
                row_number() over (partition by l2.order_id order by l2.ticket_id) as ticket_seq,
                count(*) over (partition by l2.order_id)                            as tickets_in_order
            from source_lines as l2
            inner join source_orders as o2 on l2.order_id = o2.order_id
        )
    ) as fee
        on l.ticket_id = fee.ticket_id

),

from_the_warehouse as (

    select sum(net_ticket_revenue_pence) as net_ticket_revenue_pence
    from {{ ref('fct_ticket_revenue') }}

),

comparison as (

    select
        from_the_warehouse.net_ticket_revenue_pence            as warehouse_ntr_pence,

        recomputed.ticket_paid_pence
            + recomputed_fees.booking_fee_pence
            - recomputed_commission.commission_pence
            - recomputed.refunds_pence                        as source_ntr_pence,

        abs(
            from_the_warehouse.net_ticket_revenue_pence
            - (
                recomputed.ticket_paid_pence
                + recomputed_fees.booking_fee_pence
                - recomputed_commission.commission_pence
                - recomputed.refunds_pence
            )
        )                                                     as variance_pence

    from from_the_warehouse
    cross join recomputed
    cross join recomputed_fees
    cross join recomputed_commission

)

select *
from comparison
where variance_pence > 1
