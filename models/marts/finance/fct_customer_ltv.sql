{{
    config(
        materialized='table',
        tags=['gold', 'finance', 'metric'],
        post_hook="{{ grant_select_to_analysts() }}"
    )
}}

/*
    ===========================================================================
    FACT: customer lifetime value -- the same Net Ticket Revenue metric,
    accumulated to customer grain.

    This is the third lens on the one headline metric, and it is deliberately
    not a different metric. Revenue per performance tells you how a show is
    doing. Yield tells you how a venue is doing. LTV tells you which audiences
    are worth acquiring, and it is the number that decides where the marketing
    budget goes.

    GRAIN: one row per customer (durable customer_id, not per SCD2 version).
    Lifetime value belongs to the person, not to a version of their record.

    WHAT MAKES THIS NON-TRIVIAL
    ---------------------------
    * The cohort must be the customer's FIRST booking month, fixed forever. A
      cohort that moves is not a cohort, and cohort retention curves computed
      against a moving definition always look better than reality.

    * Membership tier is taken from the CURRENT customer version, because the
      question "what are patrons worth" is asked about who is a patron today.
      That is the opposite of the choice made in fct_ticket_revenue, which
      attributes each historic booking to the tier held at the time. Both are
      right, for different questions -- and having both available, explicitly
      named, is the reason the SCD2 dimension is worth its cost.

    * Guest checkouts (customer_key '-1') are excluded. They are real revenue
      and they are in the revenue facts, but they are not a "customer" and
      lumping ~2,500 unrelated anonymous bookings into one synthetic person
      would produce a spectacular and entirely meaningless top LTV customer.
    ===========================================================================
*/

with ticket_revenue as (

    select *
    from {{ ref('fct_ticket_revenue') }}
    where is_revenue_eligible
      and customer_id != 'UNKNOWN'
      and customer_id is not null

),

current_customer as (

    select
        customer_id,
        customer_key,
        age_band,
        membership_tier,
        is_member,
        has_marketing_opt_in,
        postcode_district,
        customer_created_at
    from {{ ref('dim_customer') }}
    where is_current_version
      and customer_id != 'UNKNOWN'

),

per_customer as (

    select
        customer_id,

        -- ---- lifetime value ----------------------------------------------
        sum(net_ticket_revenue_pence)                     as lifetime_net_revenue_pence,
        sum(gross_ticket_revenue_pence)                   as lifetime_gross_revenue_pence,
        sum(refund_amount_pence)                          as lifetime_refunds_pence,
        sum(discount_pence)                               as lifetime_discount_pence,

        -- ---- behaviour ----------------------------------------------------
        count(distinct order_id)                          as orders_placed,
        sum(tickets_sold)                                 as tickets_purchased,
        count(distinct performance_key)                   as performances_attended,
        count(distinct production_key)                    as productions_seen,
        count(distinct venue_key)                         as venues_visited,

        min(order_date)                                   as first_order_date,
        max(order_date)                                   as latest_order_date,
        datediff('day', min(order_date), max(order_date)) as customer_tenure_days,

        -- Channel and venue affinity: the single most-used of each. MODE is
        -- the right function here; a MAX would silently return alphabetical
        -- order and look like a real answer.
        mode(sales_channel)                               as preferred_channel,
        mode(venue_key)                                   as preferred_venue_key

    from ticket_revenue
    group by customer_id

),

final as (

    select
        {{ dbt_utils.generate_surrogate_key(['per_customer.customer_id']) }}
                                                          as customer_ltv_key,
        per_customer.customer_id,
        current_customer.customer_key,

        -- attributes as they stand TODAY
        current_customer.age_band,
        current_customer.membership_tier,
        current_customer.is_member,
        current_customer.has_marketing_opt_in,
        current_customer.postcode_district,

        -- ---- the cohort, fixed at first purchase --------------------------
        date_trunc('month', per_customer.first_order_date)
                                                          as acquisition_cohort_month,
        cast(to_char(per_customer.first_order_date, 'YYYYMMDD') as integer)
                                                          as first_order_date_key,
        per_customer.first_order_date,
        per_customer.latest_order_date,
        per_customer.customer_tenure_days,

        -- ---- volume -------------------------------------------------------
        per_customer.orders_placed,
        per_customer.tickets_purchased,
        per_customer.performances_attended,
        per_customer.productions_seen,
        per_customer.venues_visited,
        per_customer.preferred_channel,
        per_customer.preferred_venue_key,

        -- ---- value --------------------------------------------------------
        {{ pounds_column('per_customer.lifetime_net_revenue_pence', 'lifetime_net_revenue_gbp') }},
        {{ pounds_column('per_customer.lifetime_gross_revenue_pence', 'lifetime_gross_revenue_gbp') }},
        {{ pounds_column('per_customer.lifetime_refunds_pence', 'lifetime_refunds_gbp') }},
        {{ pounds_column('per_customer.lifetime_discount_pence', 'lifetime_discount_gbp') }},

        cast(round(per_customer.lifetime_net_revenue_pence
             / nullif(per_customer.orders_placed, 0) / 100.0, 2) as number(18, 2))
                                                          as avg_order_value_gbp,

        -- ---- segmentation --------------------------------------------------
        -- A repeat booker is worth several times a one-time booker, so the
        -- single most actionable split is simply "have they come back".
        per_customer.orders_placed > 1                    as is_repeat_booker,

        -- Recency, for a lapse-risk view. 365 days is the business's own
        -- definition of lapsed -- roughly one full programming cycle.
        datediff('day', per_customer.latest_order_date, current_date())
                                                          as days_since_last_order,
        datediff('day', per_customer.latest_order_date, current_date()) > 365
                                                          as is_lapsed,

        -- Value tier by lifetime spend. Thresholds are business-owned, stated
        -- once, here -- not re-invented in each dashboard that needs them.
        case
            when per_customer.lifetime_net_revenue_pence >= 100000 then 'platinum (GBP 1000+)'
            when per_customer.lifetime_net_revenue_pence >=  40000 then 'gold (GBP 400-999)'
            when per_customer.lifetime_net_revenue_pence >=  15000 then 'silver (GBP 150-399)'
            when per_customer.lifetime_net_revenue_pence >      0  then 'bronze (< GBP 150)'
            else 'no net value'
        end                                               as value_tier,

        current_timestamp()                               as dbt_updated_at

    from per_customer
    left join current_customer
        on per_customer.customer_id = current_customer.customer_id

)

select * from final
