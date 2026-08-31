{{
    config(
        materialized='table',
        tags=['dimensional'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

with agents as (

    select * from {{ ref('stg_catalogue__sales_agents') }}

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['agent_id']) }}  as sales_agent_key,
        agent_id,
        agent_name,
        commission_rate,
        round(commission_rate * 100, 2)                       as commission_rate_pct,

        case
            when commission_rate >= 0.12 then 'high (12%+)'
            when commission_rate >= 0.09 then 'medium (9-12%)'
            else 'low (<9%)'
        end                                                   as commission_band,

        loaded_at                                             as source_loaded_at

    from agents

    union all

    -- Direct sales carry no commission. Modelled as a real member of the
    -- dimension rather than a null, so "revenue by sales agent" adds up to
    -- total revenue instead of quietly excluding 88% of it.
    select '0', 'DIRECT', 'Direct (no agent)', 0, 0, 'none', null
    union all
    select '-1', 'UNKNOWN', 'Unknown agent', 0, 0, 'unknown', null

)

select * from final
