# Interview drill — questions you will be asked, and how to answer

Rated 1–3 per question. A **3** is not a longer answer — it is an answer that
names the trade-off, says what you chose, and says when you would choose
differently.

**The shape of every strong answer:**
> *"[What I did]. [Why — the specific failure it prevents]. [When I'd do it
> differently]."*

---

## Data Modeling & Architecture

**"Why medallion and Kimball together? Isn't that redundant?"**
They answer different questions. Medallion is about *lifecycle* — how raw
material becomes trustworthy, and where you stand when something is wrong.
Kimball is about the *shape of the serving layer* — how someone who didn't
model the data can navigate it. Medallion alone gives you a gold layer with no
agreed grain and every analyst re-deriving revenue differently. Kimball alone
gives you nowhere to put the messy intermediate work, so it ends up inside
dimension models where nobody reviews it.

**"Why ticket grain and not order grain?"**
You can't recover seat detail from an order, and price band performance is
precisely what programming teams ask about. The cost is 4m rows instead of
1.5m; that's paid once at build time and bought back every time someone asks a
question I didn't anticipate. I'd go to order grain if the seat-level questions
genuinely didn't exist — but they always turn up eventually.

**"Why is `seats_available` on the dimension and not the fact?"**
It's a non-additive fact — a characteristic of the performance, fixed when the
show goes on sale. Summing it across ticket rows multiplies it by tickets sold,
which is how occupancy figures above 100% happen. It sits on
`dim_performance`, and yield is computed at performance grain where the
denominator is meaningful.

**"Why is `dim_customer` Type 2 but `dim_venue` Type 1?"**
The rule I apply: Type 2 where the attribute changes the meaning of a historic
fact. Membership tier does — a booking made while someone was a "friend" must
stay attributed to "friend", or every cohort analysis rewrites itself when
people upgrade. Venue capacity doesn't — the business always wants current
capacity when judging yield, and the historic saleable figure is already on the
performance record. Snapshotting everything "just in case" gives you dimensions
that are correct and unusable.

**"Why not Data Vault?"**
Data Vault earns its complexity when you have many source systems with
conflicting definitions, heavy auditability requirements, and a need to
integrate sources you haven't seen yet. Here there are three well-understood
sources and one agreed metric. Data Vault would give me hubs, links and
satellites plus a Kimball layer on top anyway — twice the objects for the same
answer. I'd reach for it in a regulated environment with a dozen systems and a
genuine need to reconstruct what any source asserted at any point in time.

**"What breaks first as this scales?"**
`int_ticket_revenue__components` is a view. At 4m rows the join is fine; at
400m it should be an incremental table so the work isn't repeated on every
downstream build. Second: `fct_ticket_revenue` clusters on
`performance_date_key`, which suits dashboard queries but not the customer-grain
LTV build — at real scale I'd consider a second clustering key or a
materialised aggregate.

---

## Data Transformation

**"Why `merge` and not `append` or `insert_overwrite`?"**
Rows in this fact mutate after they're first written. A ticket sold in March
and refunded in June must have its *March* row restated — the sale didn't move,
the money did. `append` would write a second row and double the revenue.
`insert_overwrite` would work only if refunds always landed in the same
partition as the sale, which is exactly what they don't do.

**"Why filter on `loaded_at` and not on the performance date?"**
This is the one people get wrong. Filtering on event date means anything
arriving late for an already-processed date is never picked up — revenue for a
closed period is permanently understated, silently. Ingestion time means
"process everything I haven't processed yet", which is the actual requirement.
And `int_ticket_revenue__components` takes `GREATEST(ticket.loaded_at,
refund.loaded_at)` so a refund landing today drags its original ticket back
into the window.

**"Why a 3-day lookback rather than `> max(loaded_at)`?"**
Two reasons. A batch that lands mid-run is older than the new watermark but was
never actually read — a strict `>` skips it forever. And the lookback makes the
model self-healing: a bad run is corrected by running again, without a full
refresh. Three days comes from the observed arrival lag — p99 is about 50 hours
— with headroom. Re-reading a few days costs seconds; missing revenue costs
credibility.

**"Talk me through the fee allocation."**
Booking fees are charged per order; revenue is reported per ticket, so the fee
has to be pushed down — and the pushed-down amounts must sum back to exactly
what was charged. `fee / ticket_count` looks right and isn't: £1.00 across 3
tickets is 33.33p and any rounding breaks reconciliation. So: everyone gets
`floor(fee/n)`, then the leftover pennies go one each to the first *r* tickets
in a deterministic order. Exact by construction, stable across runs because the
ordering is by `ticket_id`. And it's asserted — there's a test across all 1.5m
orders, plus a unit test pinning the indivisible case.

**"How do you know the deduplication is working?"**
A uniqueness test on `ticket_id` in staging, at error severity. If dedup broke,
that fails and the build stops. Without it, every revenue figure is about 1.5%
high and nobody notices until finance reconciles.

**"What if a source row is hard-deleted?"**
Currently a merge-only strategy, so a deleted source row persists in the fact.
Three options: a soft-delete flag from CDC, `merge` with a delete predicate, or
a periodic full refresh. I'd take the soft-delete flag — you keep the audit
trail of what was deleted and when, which the other two lose.

---

## Data Governance

**"Walk me through how you protect personal data."**
Three controls doing three different jobs. **Minimisation** — do we need this
at all, at this precision? Date of birth never leaves staging; it becomes an
age band. Full postcode becomes the outward code. **Pseudonymisation** — can an
analyst work without the raw value? Salted SHA-256, salt in an environment
variable. Cleaning happens *before* hashing, or the same person hashes two
different ways and every distinct-customer count breaks. **Access control** —
who sees the raw value when they genuinely need it? Masking policy plus RBAC.

**"Isn't masking enough on its own?"**
No, and this is the part that matters. `ATG_ANALYST` has no grant on `RAW` or
`STAGING` at all. Plaintext email exists in both. If an analyst could read
staging, the masking policy on the mart would be decorative. Masking without
access control isn't a control.

**"Why attach the policy in a post-hook rather than in Snowsight?"**
Because a dbt `table` materialisation replaces the object, and Snowflake drops
column-level policy attachments with the object they were on. A policy applied
by hand protects the table right up until the next production run and then
silently stops — no error, no alert, and the column still looks protected in
whatever screenshot was taken during the audit. In the post-hook it's
re-established as part of the same build, it lives next to the column it
protects, and it's reviewed in the same PR.

**"Why not tag-based masking?"**
More elegant, and what I'd use on a mature platform with a governance team
maintaining the tag taxonomy. I didn't here because column tags are *also* lost
when the object is replaced — it moves the problem rather than removing it —
unless you tag at schema level, which then applies the policy to every column
of that data type, including ones that aren't PII.

**"Some tests warn and some error. How do you decide?"**
Error when the pipeline can't be trusted. Warn when the pipeline is fine and
the world is messy. Over-refunds are real — goodwill gestures, partial refunds
topped up. Failing the whole estate's reporting because a duty manager refunded
£12 too much trains people to ignore alerts, which is worse than no alert. So:
warn, `store_failures`, and finance works through the exceptions.

**"What's the most important test in the project?"**
`assert_ntr_reconciles_to_source`. Everything else checks a property of the
pipeline — keys unique, references resolve, values in range. None of those
would catch the pipeline being internally consistent and collectively wrong: a
join dropping 2% of tickets, a filter excluding a channel. Every test still
passes; the number is still wrong. So that test goes back to RAW, recomputes
NTR by a deliberately different route, and fails the build if the two disagree
by more than a penny.

---

## Data Insight

**"How is yield calculated, and why there?"**
`sum(net_ticket_revenue) / max(seats_available)`, at performance grain. It's a
ratio of sums, not a sum of ratios, and `seats_available` is non-additive. If I
let the BI tool compute it from ticket grain, the natural default is to average
per-row values — wrong, and completely plausible-looking. Computing it once, at
the only grain where the denominator is meaningful, removes the opportunity for
anyone to get it wrong later.

**"Why `seats_available` and not `seating_capacity`?"**
House seats, production holds, wheelchair positions and technical kills were
never available to sell. Dividing by physical capacity answers "how full was
the room"; dividing by saleable seats answers "how well did we sell what we
had". Different questions, different owners — so the platform serves both and
names them unambiguously.

**"What decision does this dashboard actually change?"**
Programming and pricing. Yield per available seat is what makes a 444-seat
studio comparable to a 3,059-seat house, so it's what tells you whether a
touring production is worth rebooking. The revenue bridge is what answers
"revenue is 4% light, why" in one screen — discount up, agent mix shifted, or
refunds. Without the decomposition you can only observe that it's light.

**"Why an aggregate table rather than a semantic layer?"**
With one BI consumer and one valid grain for the ratio, an aggregate is the
simpler answer and it's faster. With three BI tools I'd want metric definitions
in one place — a dbt semantic layer — precisely so the definitions can't drift
apart. That's the trade: the aggregate is simpler now, the semantic layer
scales to more consumers.

---

## DataOps

**"Walk me through what happens when you open a pull request."**
Four gates, cheapest first: sqlfluff on changed files only; `dbt compile` to
catch broken refs, bad Jinja and malformed YAML; unit tests against fixtures;
then a real warehouse build using Slim CI. Ordered that way because there's no
point spinning up a warehouse to discover a YAML file doesn't parse. Each PR
builds into its own schema in `ATG_CI`, dropped when the PR closes.

**"What is Slim CI actually doing?"**
`state:modified+` deferred against production's manifest — build what changed
plus everything downstream, and *reference* production for everything else. A
one-line change rebuilds four models instead of twenty-six: 40 seconds instead
of 4 minutes. That's the difference between CI people wait for and CI people
route around. The production manifest is published as an artifact by the deploy
workflow, so production's state is the definition of "changed".

**"What's the difference between your unit tests and your data tests?"**
A data test asks whether the data in the warehouse is correct today. A unit
test asks whether the *logic* is correct, against fixed inputs, without
touching the warehouse. Fee allocation and the NTR formula are pure arithmetic
— easy to break in a refactor, and they fail silently. A data test only catches
that if real data happens to contain the awkward case; the unit test guarantees
it's tested on every run, in CI, before it merges.

**"How would you roll back a bad production deploy?"**
Two halves. Code: revert the PR, which re-triggers the deploy. Data: Snowflake
Time Travel — `create or replace table … clone … at (offset => -3600)` — and
beyond that, RAW is never modified in place, so any mart is rebuildable from
source. The thing that makes rollback possible is the landing zone being
immutable.

**"How do you manage secrets?"**
Nothing is in the repository. Everything is read from environment variables at
runtime; CI and CD read GitHub Secrets scoped to a protected environment.
Authentication is key-pair, not passwords — there's no shared password to
phish, rotation is a single `ALTER USER`, and there's nothing that can be
shoulder-surfed on a screen share. `pre-commit` runs `detect-private-key` as a
hard stop.

---

## The awkward ones

**"How much of this is your own work?"**
Direct and confident: *"All of it. The domain is shaped after ticketing work
I've done — that's where the design decisions come from — but this is a fresh
build on synthetic data, so nothing here belongs to a client and every choice
in it is mine. Ask me about any line."*

**"This is synthetic data. Isn't that a bit easy?"**
*"It's synthetic and deliberately dirty — the generator plants duplicate
deliveries, late arrivals, guest checkouts with no CRM record, zero-value comps
and over-refunds, because a pipeline that's never had to cope with a duplicate
isn't worth showing. Every one of those has a handler and a test."*

**"What would you do differently if you started again?"**
Have a real answer ready — deflecting here costs more than the admission.
*"I'd put contracts on the whole published dimensional interface, not just
`dim_venue`. And I'd make `int_ticket_revenue__components` an incremental table
from the start rather than a view — it's fine at this volume, but I've built in
a limit I'd have to come back and remove."*

**"What don't you know / where are you weakest here?"**
*"I haven't put this under real concurrency. Clustering and warehouse sizing
here are reasoned rather than measured — on a real estate I'd want query
profiles under actual BI load before defending those choices."*

---

## Things to say when you're stuck

- *"Let me show you rather than describe it"* — then run something.
- *"I could go deeper here, but shall we move on so we cover everything?"* —
  explicitly encouraged by the brief, and it protects your breadth score.
- *"I don't know — here's how I'd find out."* Better than a confident wrong
  answer, every time.
- *"That's a design choice I made; here's the alternative and why I didn't
  take it."*
