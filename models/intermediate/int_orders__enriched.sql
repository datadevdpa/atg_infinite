{{ config(materialized='view') }}

/*
    Intermediate: orders enriched with commercial context.

    Brings the order header together with the things that determine what the
    business actually keeps from it -- the promotion that was applied, and the
    agent (if any) whose commission comes off the top.

    Left joins throughout, deliberately. An order with no promo code and no
    agent is the normal case, not an exception, and an inner join here would
    silently delete about 70% of the revenue.
*/

with orders as (

    select * from {{ ref('stg_box_office__orders') }}

),

promotions as (

    select * from {{ ref('stg_crm__promotions') }}

),

agents as (

    select * from {{ ref('stg_catalogue__sales_agents') }}

),

final as (

    select
        orders.order_id,
        orders.performance_id,
        orders.customer_id,
        orders.ordered_at,
        orders.order_date,
        orders.sales_channel,
        orders.payment_method,
        orders.order_status,
        orders.currency_code,
        orders.ticket_count,
        orders.booking_fee_pence,
        orders.is_confirmed,
        orders.is_agent_sale,
        orders.loaded_at,
        orders.batch_id,

        -- promotion --------------------------------------------------------
        orders.promo_code,
        promotions.promo_name,
        promotions.discount_mechanic,
        promotions.discount_value                        as promo_discount_value,

        -- A promo code applied outside its validity window is a real and
        -- fairly common operational problem (a code leaks, or a legacy link
        -- keeps working). Flagged rather than corrected: it is not the
        -- platform's job to decide the sale was invalid, but it IS the
        -- platform's job to make it visible.
        orders.promo_code is not null
            and (orders.order_date < promotions.valid_from_date
                 or orders.order_date > promotions.valid_to_date)
                                                         as is_promo_out_of_window,

        -- agent ------------------------------------------------------------
        orders.agent_id,
        agents.agent_name,
        coalesce(agents.commission_rate, 0)              as agent_commission_rate

    from orders
    left join promotions
        on orders.promo_code = promotions.promo_code
    left join agents
        on orders.agent_id = agents.agent_id

)

select * from final
