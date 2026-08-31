{{ config(materialized='view') }}

with source as (

    {{ deduplicate(source('catalogue', 'cat_price_bands'), 'price_band_id') }}

),

renamed as (

    select
        price_band_id,
        venue_id,
        trim(band_name)                                  as price_band_name,
        cast(band_tier as integer)                       as price_band_tier,
        cast(standard_price_pence as integer)            as standard_price_pence,

        -- Premium and Stalls are the seats that decide whether a run is
        -- profitable. Grouping them once here keeps that definition in one place.
        case
            when band_tier <= 2 then 'premium'
            when band_tier <= 4 then 'standard'
            else 'value'
        end                                              as price_band_group,

        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
