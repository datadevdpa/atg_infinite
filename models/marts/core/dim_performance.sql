{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

/*
    Performance dimension -- one row per scheduled performance.

    A NOTE ON WHY THIS IS A DIMENSION AND NOT A FACT
    ------------------------------------------------
    seats_available is a numeric measure sitting on a dimension, which looks
    like a modelling error and is not. It is a *characteristic* of the
    performance, fixed when the show goes on sale, and it does not accumulate
    with the ticket fact -- summing it across ticket rows would multiply it by
    the number of tickets sold.

    Kimball's term for this is a non-additive fact carried on the dimension.
    Putting it here is what allows yield to be computed correctly:

        yield = sum(net_ticket_revenue) / max(seats_available)

    ...with MAX rather than SUM over the dimension attribute. Getting this
    wrong is the most common way an occupancy figure ends up above 100%.
*/

with performances as (

    select * from {{ ref('stg_catalogue__performances') }}

),

venues as (

    select venue_id, venue_key, seating_capacity from {{ ref('dim_venue') }}

),

productions as (

    select production_id, production_key from {{ ref('dim_production') }}

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['performances.performance_id']) }}
                                                          as performance_key,
        performances.performance_id,

        -- foreign keys, defaulted so a fact row can never fail to join
        coalesce(venues.venue_key, '-1')                  as venue_key,
        coalesce(productions.production_key, '-1')        as production_key,
        cast(to_char(performances.performance_date, 'YYYYMMDD') as integer)
                                                          as performance_date_key,

        performances.venue_id,
        performances.production_id,

        performances.performance_at,
        performances.performance_date,
        performances.performance_type,
        performances.performance_day_name,
        performances.performance_day_of_week,
        performances.performance_day_type,
        performances.is_discounted_performance,
        performances.is_cancelled,

        -- non-additive measures: the yield denominators
        performances.seats_available,
        venues.seating_capacity,

        performances.loaded_at                            as source_loaded_at

    from performances
    left join venues
        on performances.venue_id = venues.venue_id
    left join productions
        on performances.production_id = productions.production_id

)

select * from final
