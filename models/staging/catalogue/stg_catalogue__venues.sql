{{ config(materialized='view') }}

/*
    Staging: the venue estate.

    Venue names and seating capacities here are real, publicly documented UK
    theatre reference data. All transactional data in this platform is
    synthetic. No client data is used anywhere in this project.
*/

with source as (

    {{ deduplicate(source('catalogue', 'cat_venues'), 'venue_id') }}

),

renamed as (

    select
        venue_id,
        trim(venue_name)                                 as venue_name,
        trim(city)                                       as city,
        trim(region)                                     as region,
        cast(seating_capacity as integer)                as seating_capacity,
        lower(trim(ownership_type))                      as ownership_type,
        cast(opened_year as integer)                     as opened_year,

        -- Capacity banding is a reporting convenience the business asks for
        -- constantly ("how are the big houses doing vs the small ones").
        -- Defining it once here stops four different analysts defining it
        -- four different ways in four different dashboards.
        case
            when seating_capacity >= 2000 then 'large (2000+)'
            when seating_capacity >= 1200 then 'mid (1200-1999)'
            when seating_capacity >=  700 then 'small (700-1199)'
            else 'studio (<700)'
        end                                              as capacity_band,

        region = 'London'                                as is_london,
        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
