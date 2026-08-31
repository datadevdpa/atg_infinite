{{ config(materialized='view') }}

with source as (

    {{ deduplicate(source('catalogue', 'cat_productions'), 'production_id') }}

),

renamed as (

    select
        production_id,
        trim(production_title)                           as production_title,
        trim(genre)                                      as genre,
        trim(producer)                                   as producer_name,
        cast(is_touring as boolean)                      as is_touring,

        -- A touring production and a sit-down resident production have
        -- completely different economics: the resident show carries the
        -- house, the tour is a booking. Reporting rolls up by this constantly.
        case when is_touring then 'touring' else 'resident' end
                                                         as engagement_type,

        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
