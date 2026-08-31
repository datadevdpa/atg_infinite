{{
    config(
        materialized='incremental',
        unique_key='ticket_key',
        incremental_strategy='merge',
        on_schema_change='append_new_columns',
        cluster_by=['performance_date_key'],
        tags=['gold', 'finance', 'metric'],
        post_hook=[
            "{{ drop_row_access_policies() }}",
            "{{ apply_row_access_policy('venue_region_access', ['venue_key']) }}",
            "{{ grant_select_to_analysts() }}"
        ]
    )
}}

/*
    ===========================================================================
    FACT: Net Ticket Revenue at ticket grain.

    GRAIN: one row per ticket. Stated first, because the grain is the single
    most consequential decision in the model and everything else follows from
    it. Ticket grain is chosen over order grain because seat-level questions
    (which price bands sell, which parts of the house go unsold) are the ones
    the commercial team actually asks, and you cannot recover ticket detail
    from an order-grain fact. It is chosen over an aggregate because an
    aggregate cannot be re-cut when the question changes.

    ---------------------------------------------------------------------------
    INCREMENTAL STRATEGY, AND WHY EACH PART OF IT IS THE WAY IT IS
    ---------------------------------------------------------------------------

    strategy = merge (not append, not insert_overwrite)
        Rows in this fact MUTATE after they are first written. A ticket sold in
        March and refunded in June must have its June refund reflected on its
        March row -- the sale did not move, the money did. `append` would
        create a second row for the same ticket and double the revenue.
        `insert_overwrite` would work only if refunds always landed in the same
        partition as the sale, which is precisely what they do not do.

    filter on loaded_at (not on the event date)
        This is the part people get wrong. Filtering incrementally on
        performance_date or order_date is intuitive and silently loses data:
        anything arriving late for an already-processed date is never picked
        up again. Filtering on INGESTION time means "process everything I have
        not processed yet", which is the actual requirement. Note that
        int_ticket_revenue__components deliberately takes the GREATEST of the
        ticket's and the refund's load timestamps, so a refund landing today
        drags its original ticket back into the window.

    lookback window (var: incremental_lookback_days, default 3)
        Rather than `> max(loaded_at)`, the filter reaches back three days.
        Two reasons. First, a batch that lands mid-run would otherwise be
        skipped forever -- it is older than the new watermark but was never
        actually read. Second, it makes the model self-healing: a bad run can
        be corrected by simply running again, without a full refresh. The
        window is set from the observed arrival lag (p99 ~50 hours), with
        headroom. Re-reading a few days of rows costs seconds; missing revenue
        costs credibility.

    unique_key = ticket_key
        The merge key. Its uniqueness is not assumed -- it is tested, and the
        test failing breaks the build.

    cluster_by = performance_date_key
        Every dashboard query filters on a performance date range. Clustering
        on it lets Snowflake prune the vast majority of micro-partitions. On
        4m rows this is the difference between a dashboard that feels instant
        and one people stop using.
    ===========================================================================
*/

with revenue_components as (

    select * from {{ ref('int_ticket_revenue__components') }}

    {% if is_incremental() %}
    -- Reprocess everything ingested since the watermark, minus a lookback
    -- window that absorbs late arrivals and mid-run batches.
    where loaded_at >= (
        select coalesce(
            dateadd('day', -{{ var('incremental_lookback_days') }}, max(loaded_at)),
            '1900-01-01'::timestamp_ntz
        )
        from {{ this }}
    )
    {% endif %}

),

performances as (

    select * from {{ ref('dim_performance') }}

),

price_bands as (

    select price_band_id, price_band_key from {{ ref('dim_price_band') }}

),

promotions as (

    select promo_code, promotion_key from {{ ref('dim_promotion') }}

),

agents as (

    select agent_id, sales_agent_key from {{ ref('dim_sales_agent') }}

),

/*
    Point-in-time customer resolution.

    The customer dimension is SCD Type 2, so a customer_id matches several
    rows. Selecting the right one means finding the version that was in force
    at the moment of the ORDER, not the version in force today. This is the
    join that makes historic segmentation honest: a booking made while someone
    was a 'friend' stays attributed to 'friend' even after they upgrade.

    The range predicate is half-open [valid_from, valid_to) so that the instant
    of a change belongs to exactly one version and never to both.
*/
customers as (

    select
        customer_id,
        customer_key,
        valid_from,
        valid_to
    from {{ ref('dim_customer') }}

),

joined as (

    select
        -- ---- surrogate key for the grain -------------------------------
        {{ dbt_utils.generate_surrogate_key(['rc.ticket_id']) }}   as ticket_key,

        -- ---- degenerate dimensions (kept on the fact, by design) -------
        -- An order id and a ticket id have no attributes of their own; giving
        -- them dimension tables would create two tables of nothing but keys.
        rc.ticket_id,
        rc.order_id,
        rc.seat_row,
        rc.seat_number,

        -- ---- foreign keys ----------------------------------------------
        coalesce(p.performance_key, '-1')                          as performance_key,
        coalesce(p.venue_key, '-1')                                as venue_key,
        coalesce(p.production_key, '-1')                           as production_key,
        coalesce(pb.price_band_key, '-1')                          as price_band_key,
        coalesce(c.customer_key, '-1')                             as customer_key,
        coalesce(pr.promotion_key, '0')                            as promotion_key,
        coalesce(ag.sales_agent_key, '0')                          as sales_agent_key,

        coalesce(p.performance_date_key, -1)                       as performance_date_key,
        cast(to_char(rc.order_date, 'YYYYMMDD') as integer)        as order_date_key,

        -- ---- natural keys, for troubleshooting against the source ------
        rc.performance_id,
        rc.customer_id,

        -- ---- dates and timestamps --------------------------------------
        rc.ordered_at,
        rc.order_date,
        rc.issued_at,
        p.performance_date,
        p.performance_at,
        rc.last_refunded_at,

        -- ---- descriptive attributes on the fact ------------------------
        rc.sales_channel,
        rc.payment_method,
        rc.order_status,
        rc.ticket_status,
        rc.primary_refund_reason,

        -- ---- flags -------------------------------------------------------
        rc.is_revenue_eligible,
        rc.is_complimentary,
        rc.is_refunded_flag                                        as is_refunded,
        rc.is_cancellation_refund,
        rc.is_promo_out_of_window,
        p.is_cancelled                                             as is_performance_cancelled,

        -- ---- ADDITIVE MEASURES, in pence -------------------------------
        -- Every one of these sums correctly across every dimension. That is
        -- the definition of a fact table doing its job.
        rc.face_value_pence,
        rc.discount_pence,
        rc.ticket_price_paid_pence,
        rc.booking_fee_allocated_pence,
        rc.agent_commission_pence,
        rc.refund_amount_pence,
        rc.gross_receipts_pence,
        rc.gross_ticket_revenue_pence,
        rc.net_ticket_revenue_pence,

        -- counts, so that COUNT(*) is never the measure
        1                                                          as tickets_sold,
        rc.seats_attended,
        rc.refund_count,

        -- ---- the same measures in pounds, for BI -----------------------
        -- Converted exactly once, at the serving layer. Sigma reads these and
        -- never has to know the source stores minor units.
        {{ pounds_column('rc.face_value_pence', 'face_value_gbp') }},
        {{ pounds_column('rc.discount_pence', 'discount_gbp') }},
        {{ pounds_column('rc.booking_fee_allocated_pence', 'booking_fee_gbp') }},
        {{ pounds_column('rc.agent_commission_pence', 'agent_commission_gbp') }},
        {{ pounds_column('rc.refund_amount_pence', 'refund_gbp') }},
        {{ pounds_column('rc.gross_ticket_revenue_pence', 'gross_ticket_revenue_gbp') }},
        {{ pounds_column('rc.net_ticket_revenue_pence', 'net_ticket_revenue_gbp') }},

        -- ---- lineage / audit -------------------------------------------
        rc.loaded_at,
        '{{ invocation_id }}'                                      as dbt_invocation_id,
        current_timestamp()                                        as dbt_updated_at

    from revenue_components as rc

    left join performances as p
        on rc.performance_id = p.performance_id

    left join price_bands as pb
        on rc.price_band_id = pb.price_band_id

    left join promotions as pr
        on rc.promo_code = pr.promo_code

    left join agents as ag
        on rc.agent_id = ag.agent_id

    left join customers as c
        on rc.customer_id = c.customer_id
        and rc.ordered_at >= c.valid_from
        and rc.ordered_at <  c.valid_to

)

select * from joined
