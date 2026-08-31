{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

/*
    Venue dimension. Small, slowly changing, Type 1.

    Deliberately NOT Type 2. A venue's capacity does change (a refurbishment
    removes a row of seats), but the business always wants current capacity
    when judging yield -- restating last year's occupancy against last year's
    seat count makes the trend line jump for a reason nobody cares about.
    Where the historic figure genuinely matters it is already captured on the
    performance record as seats_available, at the time the show went on sale.

    That is the general rule applied throughout this dimensional layer: use
    Type 2 where the attribute changes the meaning of a historic fact, and
    Type 1 where it does not. Snapshotting everything "just in case" is how
    you end up with a dimension nobody can join to correctly.
*/

with venues as (

    select * from {{ ref('stg_catalogue__venues') }}

),

final as (

    select
        -- Explicit casts on every column. This model carries an enforced
        -- dbt contract (see _core__models.yml), so the types the model
        -- produces and the types the contract declares must agree exactly.
        -- Casting here rather than relying on inference means the contract
        -- fails at build time on a real change, not on a type-inference quirk.
        cast({{ dbt_utils.generate_surrogate_key(['venue_id']) }} as varchar(32)) as venue_key,
        cast(venue_id        as varchar(20))                 as venue_id,
        cast(venue_name      as varchar(120))                as venue_name,
        cast(city            as varchar(80))                 as city,
        cast(region          as varchar(80))                 as region,
        cast(seating_capacity as number(38, 0))              as seating_capacity,
        cast(capacity_band   as varchar(40))                 as capacity_band,
        cast(ownership_type  as varchar(20))                 as ownership_type,
        cast(opened_year     as number(38, 0))               as opened_year,
        cast(is_london       as boolean)                     as is_london,
        cast(loaded_at       as timestamp_ntz)               as source_loaded_at

    from venues

    union all

    -- Unknown member. Every dimension gets one. A fact row whose dimension
    -- reference does not resolve must still join, or the revenue on it
    -- silently disappears from every report built on an inner join.
    select
        cast('-1'             as varchar(32))                as venue_key,
        cast('UNKNOWN'        as varchar(20))                as venue_id,
        cast('Unknown venue'  as varchar(120))               as venue_name,
        cast('Unknown'        as varchar(80))                as city,
        cast('Unknown'        as varchar(80))                as region,
        cast(0                as number(38, 0))              as seating_capacity,
        cast('unknown'        as varchar(40))                as capacity_band,
        cast('unknown'        as varchar(20))                as ownership_type,
        cast(null             as number(38, 0))              as opened_year,
        cast(false            as boolean)                    as is_london,
        cast(null             as timestamp_ntz)              as source_loaded_at

)

select * from final
