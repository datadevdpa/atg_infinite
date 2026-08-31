{{ config(materialized='view') }}

/*
    Staging: third-party sales agents.

    commission_rate is the single most consequential column in the catalogue.
    Agent commission is the difference between gross bookings and money the
    business actually keeps, and at 6.5%-14% it is large enough that ignoring
    it makes agent channels look far more profitable than they are.
*/

with source as (

    {{ deduplicate(source('catalogue', 'cat_sales_agents'), 'agent_id') }}

),

renamed as (

    select
        agent_id,
        trim(agent_name)                                 as agent_name,
        cast(commission_rate as number(6, 4))            as commission_rate,
        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

)

select * from renamed
