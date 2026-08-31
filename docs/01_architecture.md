# Architecture

## The business problem

A live entertainment group operates ten theatres. Every night, in every house,
seats either sell or they do not, and the difference between a profitable run
and an unprofitable one is a few percentage points of yield. The commercial
team needs to answer three questions, continuously:

1. **What did we actually make?** Not gross bookings — what we kept, after
   discounts, booking fees, agent commission and refunds.
2. **Which venues and productions are performing?** Fairly, across houses that
   range from 444 seats to 3,059.
3. **Which audiences are worth acquiring?** What a booker is worth over their
   lifetime, by cohort and channel.

All three are the same metric at different grains. That is the central design
decision of this platform, and everything else follows from it.

**Net Ticket Revenue** is the metric. Yield is NTR per available seat. Lifetime
value is NTR accumulated per customer. One fact table serves all three.

---

## Layered architecture: medallion, with a Kimball gold layer

```
   SOURCE SYSTEMS          RAW              STAGING          INTERMEDIATE         MARTS
  ┌───────────────┐   ┌───────────┐    ┌──────────────┐   ┌───────────────┐  ┌──────────────┐
  │ Box Office    │──▶│           │───▶│ stg_box_     │──▶│ int_orders__  │─▶│ dim_*        │
  │  orders       │   │  bronze   │    │  office__*   │   │   enriched    │  │ fct_ticket_  │
  │  order_lines  │   │  landing  │    │              │   │ int_ticket_   │  │   revenue    │
  │  refunds      │   │  zone     │    │ dedup        │   │   lines__fee_ │  │ fct_perf_    │
  ├───────────────┤   │           │    │ rename       │   │   allocated   │  │   revenue    │
  │ Catalogue     │──▶│ source-   │───▶│ recast       │──▶│ int_refunds__ │─▶│ fct_customer │
  │  venues       │   │ shaped,   │    │ hash PII     │   │   by_ticket   │  │   _ltv       │
  │  performances │   │ append-   │    │              │   │ int_ticket_   │  │              │
  │  price bands  │   │ only,     │    │ VIEWS        │   │   revenue__   │  │ TABLES       │
  ├───────────────┤   │ never     │    │ (cheap,      │   │   components  │  │ (BI reads    │
  │ CRM           │──▶│ modified  │───▶│  always      │──▶│               │─▶│  these)      │
  │  customers    │   │ in place  │    │  fresh)      │   │ VIEWS         │  │              │
  │  promotions   │   │           │    │              │   │ business      │  │ + SCD2 dim   │
  └───────────────┘   └───────────┘    └──────────────┘   │ logic         │  │   from       │
                                                           └───────────────┘  │   snapshot   │
        EL: Python          dbt ─────────────────────────────────────────────▶└──────────────┘
        PUT + COPY                                                                   │
                                                                                     ▼
                                                                                   Sigma
```

### Why medallion *and* Kimball, rather than one or the other

They answer different questions and it is a mistake to treat them as
alternatives.

**Medallion is about data lifecycle** — how raw material becomes trustworthy.
It gives you a place to stand when something is wrong: RAW is what arrived,
staging is what it means, marts are what the business agreed.

**Kimball is about the shape of the serving layer** — how a business user
navigates data they did not model. Conformed dimensions and additive facts are
what let someone drag "venue" next to "revenue" in Sigma and get an answer that
is right, without knowing anything about joins.

Using only medallion gives you a clean gold layer with no agreed grain, and
every analyst re-deriving revenue slightly differently. Using only Kimball
gives you a star schema with nowhere to put the messy intermediate work, so it
ends up inside the dimension models where nobody can review it.

### Layer responsibilities, and the rules that keep them honest

| Layer | Materialisation | Allowed to do | Explicitly *not* allowed to do |
|---|---|---|---|
| **RAW** | table | Receive exactly what the source sent | Any cleaning, renaming or filtering |
| **Staging** | view | Rename, recast, deduplicate, hash PII, make implicit rules explicit | Join to another source, aggregate |
| **Intermediate** | view | Business logic, joins, allocation, aggregation to a working grain | Be read by BI |
| **Marts** | table | Serve a stable, documented, tested interface | Contain logic nobody has reviewed |

The staging rule — *one model per source table, no joins* — is the one people
argue about and the one that pays for itself. It means every source table has
exactly one place where its quirks are handled. When the box office changes a
column, there is one file to open.

### Why staging and intermediate are views, not tables

Views cost nothing to build and are always current. Staging models are thin —
rename, cast, one QUALIFY — and Snowflake pushes all of that into the query
that reads them, so materialising them would buy nothing but storage and a
staleness window.

The marts are tables because BI reads them repeatedly and the work should be
done once, at build time, not on every dashboard refresh.

The exception to watch for: if an intermediate view is referenced by several
downstream models, Snowflake re-computes it each time. `int_ticket_revenue__components`
is referenced once, so a view is right. If a second consumer appeared, it
should become a table.

---

## The dimensional model

**Grain of the atomic fact: one row per ticket.**

Stated first because it is the most consequential decision in the model.

- Not order grain — you cannot recover seat-level detail from an order, and
  price band performance is exactly what programming teams ask about.
- Not an aggregate — an aggregate answers the questions you thought of.
- Ticket grain is the lowest grain at which a revenue event exists. Below it
  there is nothing.

The cost is volume: ~4 million rows. That cost is paid once, in the incremental
build, and bought back every time somebody asks a question nobody anticipated.

### Type 1 or Type 2?

The rule applied throughout: **Type 2 where the attribute changes the meaning
of a historic fact; Type 1 where it does not.**

- `dim_customer` is **Type 2**. Membership tier is what marketing segments on
  and it changes. A booking made when someone was a "friend" must stay
  attributed to "friend", or every historic cohort analysis silently rewrites
  itself every time someone upgrades.
- `dim_venue` is **Type 1**. Capacity changes after a refurbishment, but the
  business always wants *current* capacity when judging yield. Where the
  historic figure genuinely matters, it is already on the performance record.

Snapshotting everything "just in case" produces dimensions that are correct and
unusable, because every join needs a validity predicate that nobody remembers
to write.

### Unknown members, not NULLs

Every dimension carries a `-1` unknown member, and `dim_sales_agent` and
`dim_promotion` also carry a `0` member for the legitimately-absent case
(a direct sale, no promo code).

This matters more than it looks. ~0.3% of orders are guest checkouts with a
`customer_id` that has no CRM record. If those facts were dropped, or joined
with an inner join, real revenue would vanish from every report — by a small,
permanent, unexplained amount. Distinguishing "unknown" from "not applicable"
means "revenue by agent" sums to total revenue instead of excluding 88% of it.

---

## Handling late-arriving data

This is the design constraint that shapes the incremental strategy, so it is
worth stating plainly.

A ticket is sold in March. In June, the customer is refunded. **The revenue for
March changes in June.**

That has three consequences:

1. The fact must be **mutable** — `merge`, not `append`. An append strategy
   would write a second row and double the revenue.
2. The incremental filter must be on **ingestion time, not event time**.
   Filtering on `performance_date` would never revisit March, and the refund
   would be lost forever.
3. `int_ticket_revenue__components` takes `GREATEST(ticket.loaded_at,
   refund.loaded_at)` so that a refund landing today drags its original ticket
   back into the processing window.

Plus a **3-day lookback** rather than a strict `> max(loaded_at)`, which makes
the model self-healing: a bad run is fixed by running again, and a batch that
landed mid-run is not skipped forever.

---

## What I would do differently at scale

Worth being honest about, because "what are the limits of this design" is a
fair question.

- **`int_ticket_revenue__components` as a view** is fine at 4m rows. At 400m it
  should be an incremental table itself, so the join work is not repeated.
- **No semantic layer.** Metrics are defined in the marts. That is the right
  call when there is one consumer; with three BI tools, a dbt semantic layer or
  metric definitions would stop the definitions drifting apart.
- **The EL is a Python script.** Fine for a controlled, understood source. In
  production I would use a managed connector (Fivetran, Airbyte) for anything
  with a vendor API, and keep bespoke code only for sources that genuinely need
  it — the maintenance burden of hand-written extractors is chronically
  underestimated.
- **Contracts on one dimension only.** The published dimensional interface
  should all be contracted; I started with the most consumed object.
