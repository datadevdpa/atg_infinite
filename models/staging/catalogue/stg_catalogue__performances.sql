{{ config(materialized='view') }}

/*
    Staging: the performance schedule -- the event grain of the business.

    Note the distinction between seating_capacity (on the venue) and
    seats_available (here). Capacity is the physical house. Seats available is
    what the box office could actually sell, after house seats, production
    holds, wheelchair positions and kills for sound desks and lighting.

    Which of the two you divide by decides whether your yield metric means
    "how full was the room" or "how well did we sell what we had to sell".
    They are different questions with different owners, so the platform serves
    both and names them unambiguously.
*/

with source as (

    {{ deduplicate(source('catalogue', 'cat_performances'), 'performance_id') }}

),

renamed as (

    select
        performance_id,
        production_id,
        venue_id,

        cast(performance_ts as timestamp_ntz)            as performance_at,
        cast(performance_ts as date)                     as performance_date,
        lower(trim(performance_type))                    as performance_type,
        cast(seats_available as integer)                 as seats_available,
        cast(is_cancelled as boolean)                    as is_cancelled,

        -- Day-part and day-of-week are the two attributes every scheduling
        -- conversation starts from, so they are derived once, here.
        dayname(cast(performance_ts as date))            as performance_day_name,
        dayofweekiso(cast(performance_ts as date))       as performance_day_of_week,
        case
            when dayofweekiso(cast(performance_ts as date)) in (5, 6, 7) then 'weekend'
            else 'weekday'
        end                                              as performance_day_type,

        -- Previews are discounted and press nights are papered. Neither is a
        -- fair comparison against a full-price evening performance, and
        -- treating them as one is a classic way to misread a show's health.
        performance_type in ('preview', 'press_night')   as is_discounted_performance,

        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
