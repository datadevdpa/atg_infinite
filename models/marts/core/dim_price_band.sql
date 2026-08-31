{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

with price_bands as (

    select * from {{ ref('stg_catalogue__price_bands') }}

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['price_band_id']) }} as price_band_key,
        price_band_id,
        venue_id,
        price_band_name,
        price_band_tier,
        price_band_group,
        standard_price_pence,
        {{ pounds_column('standard_price_pence', 'standard_price_gbp') }},
        loaded_at                                                 as source_loaded_at

    from price_bands

    union all

    select
        '-1', 'UNKNOWN', 'UNKNOWN', 'Unknown band', 99,
        'unknown', 0, 0, null

)

select * from final
