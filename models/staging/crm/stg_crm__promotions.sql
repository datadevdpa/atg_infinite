{{ config(materialized='view') }}

with source as (

    {{ deduplicate(source('crm', 'crm_promotions'), 'promo_code') }}

),

renamed as (

    select
        upper(trim(promo_code))                          as promo_code,
        trim(promo_name)                                 as promo_name,
        lower(trim(discount_type))                       as discount_type,
        cast(discount_value as number(10, 2))            as discount_value,
        cast(valid_from as date)                         as valid_from_date,
        cast(valid_to as date)                           as valid_to_date,

        -- Percentage and fixed-amount promotions behave completely
        -- differently at the extremes: a 50% off code on a premium seat costs
        -- far more than a GBP 5 code, and finance forecasts them separately.
        case
            when discount_type = 'percent' then 'percentage'
            else 'fixed_amount'
        end                                              as discount_mechanic,

        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
