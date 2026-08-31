# Net Ticket Revenue — metric definition

## The definition

> **Net Ticket Revenue** is what the business keeps from selling a seat, after
> everything that reduces it.

```
NTR  =   face value            what the seat was priced at
       − discount              promotions and concessions given away
       + booking fee           what we charge for the transaction
       − agent commission      what a third party keeps for selling it
       − refunds               what we gave back
```

Computed at **ticket grain** in `int_ticket_revenue__components`, stored at
ticket grain in `fct_ticket_revenue`, and aggregated to performance and
customer grain in the two derived facts.

## Why this definition and not a simpler one

Three simpler definitions are in common use and each is wrong in a way that
matters:

**Gross bookings** (face value only). Overstates by 10–25% depending on
channel. A production that looks profitable on gross bookings can be losing
money once a 14% agent commission and a 25% members' promotion come off.

**Cash received.** Correct for treasury, wrong for commercial analysis. It
attributes revenue to the day money moved rather than the performance it
belongs to, so a January show sold in October appears as October revenue.

**Face value minus refunds.** Ignores booking fees, which at £2.85 per ticket
across ~4m tickets is not a rounding error — it is one of the largest single
lines in the calculation, and it varies by channel (zero at the box office
window, £3.50 by phone).

## The SQL, and what each join is doing

```sql
-- The core of int_ticket_revenue__components, simplified.

select
    tl.ticket_id,

    tl.face_value_pence,
    tl.discount_pence,
    tl.ticket_price_paid_pence,          -- face − discount
    tl.booking_fee_allocated_pence,      -- order fee, allocated to ticket grain

    -- commission is charged on gross receipts, per the agent contracts
    round(
      (tl.ticket_price_paid_pence + tl.booking_fee_allocated_pence)
      * coalesce(o.agent_commission_rate, 0)
    )                                    as agent_commission_pence,

    coalesce(r.refund_amount_pence, 0)   as refund_amount_pence,

    case when o.is_confirmed then
          tl.ticket_price_paid_pence
        + tl.booking_fee_allocated_pence
        - agent_commission_pence
        - refund_amount_pence
    else 0 end                           as net_ticket_revenue_pence

from int_ticket_lines__fee_allocated  tl
inner join int_orders__enriched       o  on tl.order_id  = o.order_id
left  join int_refunds__by_ticket     r  on tl.ticket_id = r.ticket_id
```

| Join | Type | Why |
|---|---|---|
| `int_orders__enriched` | **inner** | A ticket line without an order header is orphaned data, not revenue. It should be zero rows, and a relationships test asserts it. |
| `int_refunds__by_ticket` | **left** | Most tickets are never refunded. An inner join here would reduce the fact to only the ~3% that were. |
| refunds pre-aggregated | — | A ticket can have more than one refund row. Joining `bo_refunds` directly would **fan out the fact and double-count the sale**. This is the single most dangerous join in the model. |

## Three things in this calculation that are easy to get wrong

### 1. Booking fee allocation must be penny-exact

Fees are charged per order; revenue is reported per ticket. The obvious
`booking_fee / ticket_count` loses pennies whenever the division is not exact —
£1.00 across 3 tickets is 33.33p each, and any rounding breaks reconciliation.

**Largest-remainder allocation**: everyone gets `floor(fee / n)`, then the
leftover pennies go one each to the first *r* tickets in a deterministic order.
Allocations sum back to the charged fee exactly, by construction.

Asserted by `tests/assert_booking_fee_allocation_is_exact.sql` across all
~1.5m orders on every build, and pinned by a unit test for the indivisible case.

### 2. Money is integer pence until the very last step

Every intermediate calculation is integer arithmetic. The single conversion to
a decimal happens in the mart, once. Doing arithmetic in floats and rounding at
the end produces figures that are a few pence out and impossible to explain.

### 3. Cancelled orders keep their row but contribute zero

Deleting them would make revenue correct and cancellation analysis impossible.
Carrying them with `is_revenue_eligible = false` and NTR forced to zero gives
both, and means a naive `SUM` cannot accidentally include a sale that never
completed.

## The derived lenses

### Yield — comparability across houses

```sql
yield_per_available_seat_gbp
    = sum(net_ticket_revenue) / max(seats_available)
```

Computed in `fct_performance_revenue`, at performance grain, because that is
the only grain where the denominator is meaningful.

**Why not let the BI tool compute it.** Yield is a *ratio of sums*, not a sum
of ratios, and `seats_available` is non-additive. Left to a BI tool, the
natural default is to average the per-row values — which is wrong, and looks
entirely plausible. Computing it once, in the warehouse, at the grain where the
denominator exists, removes the opportunity to get it wrong.

`seats_available` (saleable) rather than `seating_capacity` (physical), because
house seats, production holds and technical kills were never available to sell.
Both are exposed, named unambiguously, because the two questions have different
owners.

### Lifetime value — where to spend acquisition budget

```sql
lifetime_net_revenue_gbp = sum(net_ticket_revenue) per customer
acquisition_cohort_month = month of FIRST order, fixed forever
```

The cohort must be fixed at first purchase. A cohort that moves is not a
cohort, and retention curves computed against a moving definition always look
better than reality.

Note the deliberate asymmetry with the fact table: `fct_customer_ltv` uses the
customer's **current** membership tier ("what are patrons worth today"), while
`fct_ticket_revenue` attributes each historic booking to the tier held **at the
time** ("what did patrons spend while they were patrons"). Both are right, for
different questions. Having both available and explicitly named is the reason
the Type 2 dimension earns its cost.

## Business impact

| Question | Where it is answered | What changes as a result |
|---|---|---|
| Which productions actually make money? | `fct_performance_revenue` by production | Programming decisions for the next season |
| Which venues underperform for their size? | `yield_per_available_seat_gbp` | Where marketing spend and pricing attention goes |
| What is a promotion costing us? | `discount_pence` in the decomposition | Whether a promo is renewed |
| Are agent channels worth their commission? | `agent_commission_pence` by channel | Contract renegotiation |
| Which audiences to acquire? | `fct_customer_ltv` by cohort and channel | Acquisition budget allocation |

## How the number is proved

`tests/assert_ntr_reconciles_to_source.sql` recomputes NTR **directly from the
RAW tables by a deliberately different route** — aggregating booking fees at
order grain rather than allocating them — and fails the build if the two
totals differ by more than one penny.

That is the difference between a number that is tested and a number that is
trusted. Every other test in the suite checks a property of the pipeline. This
one checks the answer.
