{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

with productions as (

    select * from {{ ref('stg_catalogue__productions') }}

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['production_id']) }} as production_key,
        production_id,
        production_title,
        genre,
        producer_name,
        engagement_type,
        is_touring,
        loaded_at                                                as source_loaded_at

    from productions

    union all

    select
        '-1', 'UNKNOWN', 'Unknown production', 'Unknown',
        'Unknown', 'unknown', false, null

)

select * from final
