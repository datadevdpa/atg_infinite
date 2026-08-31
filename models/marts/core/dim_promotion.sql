{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

with promotions as (

    select * from {{ ref('stg_crm__promotions') }}

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['promo_code']) }} as promotion_key,
        promo_code,
        promo_name,
        discount_type,
        discount_mechanic,
        discount_value,
        valid_from_date,
        valid_to_date,
        loaded_at                                             as source_loaded_at

    from promotions

    union all

    -- Two distinct "no dimension" cases, and conflating them loses
    -- information: '-1' means the promo code on the order does not exist in
    -- the catalogue (a data problem), '0' means no code was used at all (the
    -- normal case, ~73% of orders). One needs investigating, the other does not.
    select '-1', 'UNKNOWN', 'Unknown promotion', 'unknown', 'unknown', 0, null, null, null
    union all
    select '0',  'NONE',    'No promotion',      'none',    'none',    0, null, null, null

)

select * from final
