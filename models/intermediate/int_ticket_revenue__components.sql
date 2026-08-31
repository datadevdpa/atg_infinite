{{ config(materialized='view') }}

/*
    ===========================================================================
    Intermediate: NET TICKET REVENUE, decomposed.

    This is the model the whole platform exists to produce. Everything upstream
    feeds it; everything downstream aggregates it.

    THE METRIC
    ----------
        Net Ticket Revenue
          =   face value            (the printed price of the seat)
            - discount              (promotions and concessions given away)
            + booking fee           (what we charge for the transaction)
            - agent commission      (what a third party keeps for selling it)
            - refunds               (what we gave back)

    WHY DECOMPOSED RATHER THAN A SINGLE EXPRESSION
    ----------------------------------------------
    Every component is stored as its own column, and NTR is their sum. This is
    not verbosity for its own sake -- it is what makes the number defensible.
    When finance says "revenue looks 4% light this month", the answer is
    available in one query: discount is up 6% because a promo ran, agent mix
    shifted towards the 14% commission partner, refunds are flat. A single
    net_revenue column can only tell you that it is 4% light.

    It also makes the metric auditable. tests/assert_ntr_reconciles.sql
    recomputes NTR straight from the raw source tables and fails the build if
    it disagrees with this model by even a penny.

    DESIGN DECISIONS WORTH DEFENDING
    --------------------------------
    * Integer pence throughout. Money is never held in a float. The single
      conversion to a decimal happens in the mart, once.

    * Commission is charged on gross receipts (ticket paid + booking fee), not
      on face value. That matches how the agent contracts are actually written.
      It is a business rule, so it is stated here in one place rather than
      re-derived by whoever writes the next dashboard.

    * A cancelled order keeps its row but contributes zero revenue. Deleting
      the row would make revenue correct and cancellation analysis impossible.
      Carrying it with is_revenue_eligible = false gives both, and means a
      naive SUM over the fact cannot accidentally include a sale that never
      completed.

    * Complimentary tickets (face value 0) are real attendance and count
      towards occupancy, but are excluded from average-ticket-price
      calculations by the is_complimentary flag. A comp is not a GBP 0 sale;
      it is not a sale.
    ===========================================================================
*/

with ticket_lines as (

    select * from {{ ref('int_ticket_lines__fee_allocated') }}

),

orders as (

    select * from {{ ref('int_orders__enriched') }}

),

refunds as (

    select * from {{ ref('int_refunds__by_ticket') }}

),

joined as (

    select
        ticket_lines.ticket_id,
        ticket_lines.order_id,
        ticket_lines.performance_id,
        ticket_lines.price_band_id,
        ticket_lines.seat_row,
        ticket_lines.seat_number,
        ticket_lines.ticket_status,
        ticket_lines.issued_at,
        ticket_lines.issued_date,
        ticket_lines.is_complimentary,
        ticket_lines.tickets_in_order,

        orders.customer_id,
        orders.ordered_at,
        orders.order_date,
        orders.sales_channel,
        orders.payment_method,
        orders.order_status,
        orders.is_confirmed,
        orders.promo_code,
        orders.discount_mechanic,
        orders.is_promo_out_of_window,
        orders.agent_id,
        orders.agent_commission_rate,

        -- ---- revenue components, in integer pence -----------------------
        ticket_lines.face_value_pence,
        ticket_lines.discount_pence,
        ticket_lines.ticket_price_paid_pence,
        ticket_lines.booking_fee_allocated_pence,

        coalesce(refunds.refund_amount_pence, 0)         as refund_amount_pence,
        coalesce(refunds.refund_count, 0)                as refund_count,
        refunds.last_refunded_at,
        coalesce(refunds.is_cancellation_refund, false)  as is_cancellation_refund,
        refunds.primary_refund_reason,

        -- The later of the two ingestion timestamps. THIS is the incremental
        -- watermark: a refund landing today must pull its ticket back into the
        -- incremental window even though the ticket itself was sold in March.
        greatest(
            ticket_lines.loaded_at,
            coalesce(refunds.refund_loaded_at, ticket_lines.loaded_at)
        )                                                as loaded_at

    from ticket_lines
    inner join orders
        on ticket_lines.order_id = orders.order_id
    left join refunds
        on ticket_lines.ticket_id = refunds.ticket_id

),

with_commission as (

    select
        *,

        -- gross receipts: everything the customer actually handed over
        ticket_price_paid_pence + booking_fee_allocated_pence
                                                         as gross_receipts_pence,

        -- Agent commission. round(), not floor() or cast(): rounding half-up
        -- to the nearest penny is what the agent contracts specify, and
        -- truncating would systematically under-report what we owe.
        cast(
            round((ticket_price_paid_pence + booking_fee_allocated_pence) * agent_commission_rate)
            as integer
        )                                                as agent_commission_pence

    from joined

),

final as (

    select
        *,

        is_confirmed                                     as is_revenue_eligible,

        -- ---- THE METRIC --------------------------------------------------
        case
            when is_confirmed then
                gross_receipts_pence
                - agent_commission_pence
                - refund_amount_pence
            else 0
        end                                              as net_ticket_revenue_pence,

        -- Revenue before refunds. The business tracks both: gross tells you
        -- how well you sold, net tells you what you kept.
        case
            when is_confirmed then gross_receipts_pence - agent_commission_pence
            else 0
        end                                              as gross_ticket_revenue_pence,

        -- Attendance is not the same as a sale. A refunded ticket was sold and
        -- then un-sold; a comp was never sold but the seat is occupied.
        case
            when is_confirmed and not is_refunded_flag then 1
            else 0
        end                                              as seats_attended

    from (
        select
            *,
            refund_count > 0                             as is_refunded_flag
        from with_commission
    )

)

select * from final
