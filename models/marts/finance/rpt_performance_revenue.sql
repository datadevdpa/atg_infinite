{{
    config(
        materialized='view',
        tags=['gold', 'reporting', 'bi'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

/*
    ===========================================================================
    REPORTING VIEW: the flattened surface the BI tool reads.

    WHY THIS EXISTS, GIVEN THERE IS ALREADY A STAR SCHEMA
    -----------------------------------------------------
    The star schema is the MODEL. This is a SERVING VIEW on top of it, and the
    distinction is deliberate.

    A star schema is the right shape for the warehouse: conformed dimensions,
    additive facts, one place where each attribute is defined, and no
    duplication to drift out of sync. It is not, however, the most convenient
    thing to hand a business user in a BI tool -- doing so means every analyst
    reconstructs the same four joins, and any one of them can get a join
    direction or a grain wrong and produce a number nobody can reconcile.

    So the joins are resolved ONCE, here, by the people who own the model, and
    the BI tool reads a flat, wide, correctly-grained surface. Sigma still has
    the underlying dimensions available if someone needs to go deeper.

    The cost is a small amount of duplication -- venue_name now appears in two
    places. That is acceptable because this is a view, not a table: there is no
    second copy of the data, and it cannot drift from dim_venue because it IS
    dim_venue, read at query time.

    THE GRAIN IS UNCHANGED: one row per performance. That matters, because it
    means every additive measure below still sums correctly, and the yield and
    occupancy ratios are still computed at the only grain where their
    denominator is meaningful. A "reporting view" that quietly changes grain is
    how BI layers start disagreeing with the warehouse.
    ===========================================================================
*/

with performance_revenue as (

    select * from {{ ref('fct_performance_revenue') }}

),

venues as (

    select
        venue_key,
        venue_name,
        city,
        region,
        capacity_band,
        ownership_type,
        is_london
    from {{ ref('dim_venue') }}

),

productions as (

    select
        production_key,
        production_title,
        genre,
        producer_name,
        engagement_type,
        is_touring
    from {{ ref('dim_production') }}

),

dates as (

    select
        date_key,
        calendar_date,
        calendar_year,
        calendar_month,
        calendar_month_name,
        month_start_date,
        calendar_quarter,
        financial_year,
        financial_period,
        day_name,
        is_weekend,
        is_panto_season,
        is_school_holiday
    from {{ ref('dim_date') }}

)

select
    -- ---- keys, kept so the star is still navigable from here -------------
    pr.performance_key,
    pr.performance_id,
    pr.venue_key,
    pr.production_key,
    pr.performance_date_key,

    -- ---- venue -----------------------------------------------------------
    v.venue_name,
    v.city,
    v.region,
    v.capacity_band,
    v.ownership_type,
    v.is_london,

    -- ---- production ------------------------------------------------------
    p.production_title,
    p.genre,
    p.producer_name,
    p.engagement_type,
    p.is_touring,

    -- ---- when ------------------------------------------------------------
    pr.performance_date,
    pr.performance_type,
    pr.performance_day_type,
    d.calendar_year,
    d.calendar_month,
    d.calendar_month_name,
    d.month_start_date,
    d.calendar_quarter,
    d.financial_year,
    d.financial_period,
    d.day_name,
    d.is_weekend,
    d.is_panto_season,
    d.is_school_holiday,

    -- ---- volume ----------------------------------------------------------
    pr.tickets_sold,
    pr.seats_attended,
    pr.complimentary_tickets,
    pr.refunded_tickets,
    pr.orders_placed,
    pr.distinct_customers,
    pr.seats_available,
    pr.seating_capacity,
    pr.is_performance_cancelled,

    -- ---- the revenue bridge, component by component ----------------------
    pr.face_value_gbp,
    pr.discount_gbp,
    pr.booking_fee_gbp,
    pr.agent_commission_gbp,
    pr.refund_gbp,
    pr.gross_ticket_revenue_gbp,
    pr.net_ticket_revenue_gbp,
    pr.avg_ticket_price_gbp,

    -- ---- the derived metrics --------------------------------------------
    -- Pre-computed per performance. NOTE FOR THE BI LAYER: to aggregate
    -- these across performances, take sum(numerator)/sum(denominator) -- NOT
    -- the average of this column. Averaging a ratio weights a 444-seat studio
    -- the same as a 3,059-seat house, which is wrong and looks plausible.
    pr.yield_per_available_seat_gbp,
    pr.yield_per_capacity_seat_gbp,
    pr.occupancy_pct,
    pr.discount_rate_pct,
    pr.net_revenue_per_attendee_gbp

from performance_revenue as pr
left join venues      as v on pr.venue_key = v.venue_key
left join productions as p on pr.production_key = p.production_key
left join dates       as d on pr.performance_date_key = d.date_key
