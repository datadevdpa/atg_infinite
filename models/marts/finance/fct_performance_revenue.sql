{{
    config(
        materialized='table',
        tags=['gold', 'finance', 'metric'],
        cluster_by=['performance_date_key'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

/*
    ===========================================================================
    FACT: revenue and yield, aggregated to one row per performance.

    This is where the headline metric turns into the two lenses the business
    actually manages the estate with.

        NET TICKET REVENUE  -- what a performance made.
        YIELD               -- what it made per seat it had available. This is
                               the number that lets a 444-seat studio be
                               compared fairly against a 3,059-seat house.
        OCCUPANCY           -- how full the room was.

    WHY A SEPARATE AGGREGATE RATHER THAN LETTING BI DO IT
    -----------------------------------------------------
    Two reasons, and the second is the important one.

    1. Performance. The dashboard reads ~5,700 rows instead of ~4,000,000.

    2. Correctness. Yield is a RATIO OF SUMS (total revenue / seats available),
       not a sum of ratios, and seats_available is non-additive across tickets.
       If a BI tool is left to compute this from ticket grain, the natural
       thing for it to do -- and what it will do by default -- is average the
       per-row values, which is wrong in a way that looks entirely plausible.
       Computing it once, here, at the grain where the denominator is
       meaningful, removes the opportunity for anyone to get it wrong later.

       This is the general principle: push any calculation whose correctness
       depends on the grain INTO the warehouse, and leave the BI layer to
       slice and display. A semantic layer is the alternative; an aggregate
       fact is the simpler answer when the ratio has exactly one valid grain.
    ===========================================================================
*/

with ticket_revenue as (

    select * from {{ ref('fct_ticket_revenue') }}

),

performances as (

    select * from {{ ref('dim_performance') }}

),

aggregated as (

    select
        performance_key,
        venue_key,
        production_key,
        performance_date_key,

        -- ---- additive measures -------------------------------------------
        sum(tickets_sold)                                 as tickets_sold,
        sum(seats_attended)                               as seats_attended,
        sum(case when is_complimentary then 1 else 0 end) as complimentary_tickets,
        sum(case when is_refunded then 1 else 0 end)      as refunded_tickets,

        sum(face_value_pence)                             as face_value_pence,
        sum(discount_pence)                               as discount_pence,
        sum(booking_fee_allocated_pence)                  as booking_fee_pence,
        sum(agent_commission_pence)                       as agent_commission_pence,
        sum(refund_amount_pence)                          as refund_amount_pence,
        sum(gross_ticket_revenue_pence)                   as gross_ticket_revenue_pence,
        sum(net_ticket_revenue_pence)                     as net_ticket_revenue_pence,

        count(distinct order_id)                          as orders_placed,
        count(distinct customer_id)                       as distinct_customers,

        -- Average ticket price EXCLUDES comps. A comp is not a sale at zero
        -- pounds, it is not a sale, and including it drags the average down
        -- by a few percent for no commercial reason.
        avg(case when not is_complimentary then ticket_price_paid_pence end)
                                                          as avg_ticket_price_pence

    from ticket_revenue
    where is_revenue_eligible
    group by 1, 2, 3, 4

),

final as (

    select
        aggregated.performance_key,
        aggregated.venue_key,
        aggregated.production_key,
        aggregated.performance_date_key,

        performances.performance_id,
        performances.performance_date,
        performances.performance_type,
        performances.performance_day_type,
        performances.is_cancelled                         as is_performance_cancelled,

        -- non-additive denominators, carried from the dimension
        performances.seats_available,
        performances.seating_capacity,

        aggregated.tickets_sold,
        aggregated.seats_attended,
        aggregated.complimentary_tickets,
        aggregated.refunded_tickets,
        aggregated.orders_placed,
        aggregated.distinct_customers,

        -- ---- money, in pounds --------------------------------------------
        {{ pounds_column('aggregated.face_value_pence', 'face_value_gbp') }},
        {{ pounds_column('aggregated.discount_pence', 'discount_gbp') }},
        {{ pounds_column('aggregated.booking_fee_pence', 'booking_fee_gbp') }},
        {{ pounds_column('aggregated.agent_commission_pence', 'agent_commission_gbp') }},
        {{ pounds_column('aggregated.refund_amount_pence', 'refund_gbp') }},
        {{ pounds_column('aggregated.gross_ticket_revenue_pence', 'gross_ticket_revenue_gbp') }},
        {{ pounds_column('aggregated.net_ticket_revenue_pence', 'net_ticket_revenue_gbp') }},
        {{ pounds_column('aggregated.avg_ticket_price_pence', 'avg_ticket_price_gbp') }},

        -- ---- THE DERIVED METRICS -----------------------------------------
        -- Yield: net revenue per seat we had available to sell. The single
        -- number that makes venues of wildly different sizes comparable.
        case
            when performances.seats_available > 0
            then cast(round(
                    aggregated.net_ticket_revenue_pence / 100.0
                    / performances.seats_available, 2) as number(18, 2))
        end                                               as yield_per_available_seat_gbp,

        -- The same idea against the physical house, for facilities and
        -- programming conversations rather than commercial ones.
        case
            when performances.seating_capacity > 0
            then cast(round(
                    aggregated.net_ticket_revenue_pence / 100.0
                    / performances.seating_capacity, 2) as number(18, 2))
        end                                               as yield_per_capacity_seat_gbp,

        -- Occupancy against saleable seats. Attendance, not sales: a refunded
        -- ticket is an empty seat on the night.
        case
            when performances.seats_available > 0
            then cast(round(
                    aggregated.seats_attended * 100.0
                    / performances.seats_available, 2) as number(9, 2))
        end                                               as occupancy_pct,

        -- Discount rate: how much of the printed price we gave away.
        case
            when aggregated.face_value_pence > 0
            then cast(round(
                    aggregated.discount_pence * 100.0
                    / aggregated.face_value_pence, 2) as number(9, 2))
        end                                               as discount_rate_pct,

        -- Revenue per attendee: what each person in the room was actually
        -- worth. Distinct from average ticket price, and the difference is
        -- the point -- this is net of commission and refunds and includes
        -- the booking fee, so it is what the business KEEPS per bum on seat.
        --
        -- The denominator is seats_attended, not tickets_sold: a refunded
        -- ticket was sold and then un-sold, and the seat was empty on the
        -- night. Dividing by tickets sold would understate the value of
        -- everyone who actually turned up.
        case
            when aggregated.seats_attended > 0
            then cast(round(
                    aggregated.net_ticket_revenue_pence / 100.0
                    / aggregated.seats_attended, 2) as number(18, 2))
        end                                               as net_revenue_per_attendee_gbp,

        current_timestamp()                               as dbt_updated_at

    from aggregated
    inner join performances
        on aggregated.performance_key = performances.performance_key

)

select * from final
