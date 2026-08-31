# Demo runbook — 90 minutes

**Format:** 5 min intro · 75 min across 5 pillars (15 min each) · 10 min Q&A.
Interviewers may interrupt to move on. That is fine and does not count against
you — **breadth scores as much as depth**. If you are running long on a pillar,
say "I could go deeper here, but shall we move on so we cover everything?"
That sentence is worth points.

## Before you start

**Have open, in this tab order:**

1. Terminal, in the repo, venv active, `dbt debug` already run and green
2. VS Code with the repo open
3. Snowsight — logged in, `ATG_PROD` selected, a worksheet ready
4. Sigma — dashboard open
5. GitHub — the repo, on the Actions tab
6. `target/index.html` — dbt docs, lineage graph already rendered

**Run this 15 minutes before, and leave it warm:**

```bash
dbt debug                       # confirms the connection
dbt docs generate               # so the lineage graph is ready
alter warehouse atg_transform_wh resume;   # avoid a cold-start pause on stage
```

**Do not** share a screen with credentials, `.env`, or `~/.dbt/profiles.yml`
visible. If asked about a secret: *"That's in an environment variable and a
GitHub secret — I can show you the config that reads it, not the value."*
That answer scores; showing the value loses.

---

## 0 · Overview (5 min)

Do not narrate the architecture yet. Set up the *problem*, then show one number.

> "This is a live entertainment ticketing platform — ten theatres, ~4 million
> ticket lines over 17 months. The business problem is a single metric: **Net
> Ticket Revenue** — what we actually keep after discounts, booking fees, agent
> commission and refunds.
>
> The whole platform exists to make that number correct, explainable and
> re-cuttable. Yield per seat and customer lifetime value are the same metric
> at different grains, off the same fact table.
>
> Stack is Snowflake, dbt Core and Sigma. Everything you'll see is my own
> design — the domain is shaped after ticketing work I've done, but the data is
> synthetic and the implementation is mine end to end."

**Then open Sigma and show the headline number.** Start with the outcome, not
the plumbing. It gives every later section something to refer back to.

---

## 1 · Data Modeling & Architecture (15 min)

**Show** — `docs/01_architecture.md` diagram, then **dbt docs lineage graph**
(the lineage graph is the strongest single artefact you have; it shows the
whole platform in one picture).

**Say, in this order:**

1. **The grain.** "One row per ticket. Not order grain — you can't recover seat
   detail from an order. Not an aggregate — an aggregate only answers the
   questions you thought of."
2. **Medallion and Kimball together, and why they're not alternatives.**
   Medallion is about lifecycle; Kimball is about the shape of the serving
   layer. Point at the layer responsibility table.
3. **Type 1 vs Type 2, and the rule.** "Type 2 where the attribute changes the
   meaning of a historic fact. `dim_customer` is Type 2 because membership tier
   is what marketing segments on. `dim_venue` is Type 1 because the business
   always wants current capacity when judging yield."
4. **Unknown members.** "0.3% of orders are guest checkout with no CRM record.
   That's real revenue. It lands on the `-1` member rather than being dropped."

**Have ready if they push:** why `seats_available` is on the dimension not the
fact (non-additive), and why staging models are views.

**Likely what-if:** *"Add a channel dimension."* → `sales_channel` is currently
a degenerate dimension on the fact. Talk through when that is right (no
attributes of its own) and what would justify promoting it (channel owner,
cost-to-serve, target margin).

---

## 2 · Data Transformation (15 min) — **run commands here**

This is the pillar where you must execute. Budget 6 minutes of talking, 9 of
running.

### The live sequence

```bash
# 1 — what's in the fact right now
make demo-incremental
```

That single target runs the whole story. Narrate as it goes:

| Step | What to say |
|---|---|
| rows before | "4.0m rows, watermark is 31 August." |
| generate + load | "A new day of box office data lands — including some late-arriving rows from two days ago, deliberately." |
| `dbt run --select fct_ticket_revenue` | "**Watch the row count scanned.** It's processing thousands, not 4 million." |
| rows after | "Watermark moved. New rows merged." |
| `dbt test` | "And uniqueness still holds — nothing double-counted." |

### The three points to land

1. **`merge`, not `append`.** "Rows in this fact mutate. A ticket sold in March
   and refunded in June has to have its March row restated. Append would create
   a second row and double the revenue."

2. **Filter on ingestion time, not event time.** "This is the bit people get
   wrong. If I filtered on performance date, that June refund for a March
   ticket would never be picked up — revenue for a closed period would be
   permanently overstated." Show the `is_incremental()` block.

3. **The 3-day lookback.** "Not `> max(loaded_at)`. Two reasons: a batch
   landing mid-run would otherwise be skipped forever, and the lookback makes
   the model self-healing — a bad run is fixed by running again, not by a full
   refresh."

### Then show the dbt craft

- `macros/deduplicate.sql` — "The source is at-least-once. 1.5% of rows arrive
  twice. Without this, every revenue figure is 1.5% high and nobody notices
  until finance reconciles."
- `macros/generate_schema_name.sql` — prod gets clean schema names, dev and CI
  get isolated ones.
- **`int_ticket_lines__fee_allocated`** — the largest-remainder allocation.
  This is your depth showcase; see below.

**Likely what-if:** *"Make it handle a hard delete in the source."* →
Currently merge-only, so a deleted source row persists. Options: a soft-delete
flag from CDC, or `merge` with a delete predicate, or periodic full refresh.
Say which you'd choose and why (soft-delete flag — you keep the audit trail).

---

## 3 · Data Governance (15 min) — **the strongest live demo you have**

Run this in Snowsight. It is visual, it takes 60 seconds, and it is
unarguable.

```sql
-- As the analyst role, which is what Sigma connects as
use role atg_analyst;
select customer_id, customer_email, first_name, postcode_district
from atg_prod.marts.dim_customer limit 5;
--> a***@gmail.com  |  ***  |  SW

-- Same table. Same columns. Same query.
use role atg_pii_reader;
select customer_id, customer_email, first_name, postcode_district
from atg_prod.marts.dim_customer limit 5;
--> alice.brown42@gmail.com  |  Alice  |  SW1A
```

Then the row access policy:

```sql
use role atg_analyst;
select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;  -- 10

use role atg_venue_manager_north;
select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;  -- 2
```

### What to say

**The three controls do three different jobs** — this framing scores well:

| Control | Question it answers | Where |
|---|---|---|
| **Minimisation** | Do we need this at all, at this precision? | DOB → age band; full postcode → outward code. Both dropped in staging. |
| **Pseudonymisation** | Can an analyst work without the raw value? | Salted SHA-256 in staging. Salt in an env var, never in the repo. |
| **Access control** | Who sees the raw value when they genuinely need it? | Masking policy + RBAC. |

**The point that shows seniority:** *"Masking without access control isn't a
control. `ATG_ANALYST` has no grant on RAW or STAGING at all — plaintext email
exists there. If an analyst could read staging, the masking policy on the mart
would be decorative."*

**The other one:** *"A dbt table materialisation replaces the object, and
Snowflake drops the masking policy with it. A policy applied by hand in
Snowsight protects the table until the next production run and then silently
stops. That's why attachment is a post-hook — it's part of the build."*

Then show `tests/assert_no_plaintext_pii_outside_masked_columns.sql`:
*"A control nothing verifies is an intention, not a control."*

### Data quality

```bash
dbt test --select fct_ticket_revenue
dbt build --select assert_ntr_reconciles_to_source
```

Explain the **severity policy**: *"Error when the pipeline can't be trusted.
Warn when the pipeline is fine and the world is messy."* Over-refunds are a
warn with `store_failures` — failing the estate's reporting because a duty
manager refunded £12 too much trains people to ignore alerts.

**Likely what-if:** *"Mask phone numbers too."* → `mask_phone` already exists in
`03_masking_policies.sql`; add the column to the `apply_masking_policies` map
in `dim_customer.sql`, re-run. Two lines. Do it live.

---

## 4 · Data Insight (15 min)

Sigma, connected live to `fct_performance_revenue` and `fct_customer_ltv`.

**Walk the dashboard top-down, then go behind one number.**

1. NTR trend — "the headline"
2. Yield by venue — **"this is the one that matters. It's what lets a 444-seat
   studio be compared fairly against a 3,059-seat house."**
3. The revenue bridge — face value → discount → fees → commission → refunds →
   NTR. "This is why every component is a separate column. When finance says
   revenue is 4% light, this answers it in one screen."
4. LTV by acquisition cohort

**Then show the SQL behind yield** and make the point that scores:

> "Yield is a ratio of sums, not a sum of ratios, and `seats_available` is
> non-additive. If I let the BI tool compute it from ticket grain, it would
> average the per-row values — which is wrong and looks completely plausible.
> So it's computed once, in `fct_performance_revenue`, at the only grain where
> the denominator is meaningful."

Then show the **exposure** in dbt docs — lineage running from the raw box
office feed all the way to this dashboard, with a named owner.

**Likely what-if:** *"Add revenue per available seat-hour"* or *"break yield
down by price band."* Price band is on the fact — you can add it to the
aggregate and re-point the chart live.

---

## 5 · DataOps (15 min)

**Show, in this order:**

1. **Branching.** `main` protected; feature branches; PR required. Show the
   branch protection settings.
2. **`.github/workflows/ci_pull_request.yml`** — walk the four gates and say
   *why they are in that order*: "Anything that can fail in 10 seconds runs
   before anything that takes 4 minutes. No point spinning up a warehouse to
   find out a YAML file doesn't parse."
3. **Slim CI.** `state:modified+` deferred against production's manifest.
   "A one-line change rebuilds four models instead of twenty-six. 40 seconds
   instead of 4 minutes. That's the difference between CI people wait for and
   CI people route around."
4. **A real PR.** Have one open with a green run. Show the run log and the
   test summary.
5. **Environment isolation.** Three databases, three roles, PR-scoped schemas
   that are dropped on close.
6. **`dbt docs` on GitHub Pages** — regenerated on every merge. "Documentation
   that has to be generated by hand is documentation that's out of date."

**The unit tests are your differentiator here.** Show
`_intermediate__models.yml`:

> "These aren't data tests. A data test asks whether the data is right today.
> A unit test asks whether the *logic* is right, against fixtures, without
> touching the warehouse. Fee allocation and the revenue formula are pure
> arithmetic — easy to break in a refactor, and they fail silently. A data test
> only catches that if real data happens to contain the awkward case. This
> guarantees the awkward case is tested on every run, in CI, before it merges."

```bash
dbt test --select "test_type:unit"     # runs in seconds, no warehouse data
```

**Likely what-if:** *"How would you roll back a bad production deploy?"* →
Revert the PR (code), and for data: Snowflake Time Travel
(`create or replace table … clone … at (offset => -3600)`), plus the fact that
the fact table is rebuildable from RAW because RAW is never modified in place.

---

## Q&A (10 min)

See `docs/08_interview_drill.md` for the prepared answers.

---

## Time management

| Pillar | Talk | Run | Cut first if short |
|---|---|---|---|
| Modeling | 10 | 5 | The layer responsibility table |
| Transformation | 6 | 9 | The macro tour — keep `demo-incremental` |
| Governance | 7 | 8 | The DQ severity discussion |
| Insight | 9 | 6 | The LTV cohort chart |
| DataOps | 11 | 4 | The Pages deployment |

**If you are running out of time overall**, protect: the incremental demo, the
masking role-switch demo, and the yield explanation. Those three are the
highest-scoring 6 minutes in the whole session.
