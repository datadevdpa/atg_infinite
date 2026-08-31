# Sigma — connection and dashboard build

Allow about an hour. Do it the day before, not on the morning.

## 1 · Connect Sigma to Snowflake

Sigma → **Administration → Connections → Create connection → Snowflake**

| Field | Value |
|---|---|
| Account | `JONCJGD-FR82058` |
| Warehouse | `ATG_BI_WH` |
| Database | `ATG_PROD` |
| Role | `ATG_ANALYST` |
| User | `SVC_SIGMA` (or your own user for the trial) |

**Connect as `ATG_ANALYST`, not as `ACCOUNTADMIN`.** This is a point you will
make in the governance section: the BI tool sees masked personal data because
of the role it connects as, and you can prove it live by showing a customer
email in Sigma rendering as `a***@gmail.com`. Connecting as ACCOUNTADMIN throws
that away.

If you use `SVC_SIGMA`, set its key or password first:
```sql
use role accountadmin;
alter user svc_sigma set rsa_public_key = '<public key body>';
-- or, if Sigma needs a password on the trial:
alter user svc_sigma set password = '<generated>' must_change_password = false;
```

Then **Connections → your connection → Sync now** so `ATG_PROD.MARTS` appears.

---

## 2 · The workbook — four pages

Build against `fct_performance_revenue` joined to `dim_venue`,
`dim_production` and `dim_date`. Do **not** build against
`fct_ticket_revenue` — 4 million rows will make every interaction sluggish,
and the whole point of the aggregate is that BI reads it.

### Page 1 — Executive summary

KPI tiles across the top:

| Tile | Column | Aggregation |
|---|---|---|
| Net Ticket Revenue | `net_ticket_revenue_gbp` | Sum |
| Tickets Sold | `tickets_sold` | Sum |
| Average Yield | `net_ticket_revenue_gbp` ÷ `seats_available` | **Sum ÷ Sum** |
| Occupancy | `seats_attended` ÷ `seats_available` | **Sum ÷ Sum** |
| Avg Ticket Price | `avg_ticket_price_gbp` | Weighted avg |

> **Critical:** yield and occupancy tiles must be `sum(numerator) /
> sum(denominator)`, **not** `avg(yield_per_available_seat_gbp)`. Averaging a
> pre-computed ratio weights every performance equally regardless of size,
> which gives a plausible and wrong answer. If an interviewer asks about this
> tile, that distinction is the answer they're looking for.

Then:
- **Line chart** — NTR by month, split by `region`
- **Bar chart** — NTR by `production_title`, top 10, descending

### Page 2 — Yield by venue

This is the page that carries the "Data Insight" pillar.

- **Bar chart:** `yield_per_available_seat_gbp` by `venue_name`, sorted
  descending, coloured by `capacity_band`.
  The story: capacity band and yield are *not* correlated — which is exactly
  why yield rather than raw revenue is the right comparability metric.
- **Scatter:** `seating_capacity` (x) vs `yield_per_available_seat_gbp` (y),
  one point per venue, sized by `tickets_sold`.
- **Table:** venue × performance_type, showing occupancy and yield. Previews
  and press nights will read low — have the explanation ready (they're
  discounted and papered by design).

### Page 3 — The revenue bridge

A waterfall, or a stacked bar if the waterfall is fiddly:

```
Face value  →  − Discount  →  + Booking fees  →  − Agent commission  →  − Refunds  →  NTR
```

This is your best single visual. It is the direct payoff of decomposing the
metric into columns instead of storing one net figure, and it makes the point
without you having to explain it: when revenue moves, this shows *which
component* moved.

### Page 4 — Audience value

Against `fct_customer_ltv`:

- **Bar:** count of customers by `value_tier`
- **Bar:** average `lifetime_net_revenue_gbp` by `acquisition_cohort_month`
- **Table:** `membership_tier` × repeat booking rate × average LTV
- **Tile:** repeat booker rate (`is_repeat_booker` = true, as a %)

Show a `customer_email` column somewhere on this page, masked. It is a
one-second proof that the BI layer genuinely cannot see personal data.

---

## 3 · Controls

Add page-level controls so you can respond to "can you filter that to…" live:

- Date range on `performance_date`
- Multi-select on `region` and `venue_name`
- Multi-select on `performance_type`

Being able to answer a follow-up by using the dashboard rather than writing SQL
is worth points on its own.

---

## 4 · Before the demo

- [ ] Every page loads in under 5 seconds
- [ ] You are connected as `ATG_ANALYST` and PII renders masked
- [ ] Controls work and reset cleanly
- [ ] The workbook URL matches the `exposure` declared in
      `models/marts/finance/_finance__models.yml` (update the YAML to the real
      URL — the exposure is evidence, and a broken link in it is a bad look)
- [ ] Sigma is not going to prompt for re-authentication mid-demo

---

## If Sigma doesn't work out

Do not lose the pillar. In order of preference:

1. **Snowsight dashboards** — built into Snowflake, connect natively, and
   perfectly legitimate as "a BI tool connected directly to warehouse models".
2. **Streamlit in Snowflake** — more work, but genuinely impressive.
3. **Metabase / Superset locally** against Snowflake.

Whichever you use, the *explanation* of the metric logic is what scores. The
tool is the vehicle.
