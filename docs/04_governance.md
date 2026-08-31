# Data governance

Full detail lives in the SQL, which is commented for this purpose:

- `snowflake/02_rbac.sql` — the role model
- `snowflake/03_masking_policies.sql` — masking policies and why they're
  attached by post-hook rather than by hand
- `snowflake/04_row_access_policies.sql` — row-level entitlement
- `models/staging/crm/stg_crm__customers.sql` — minimisation and hashing
- `models/marts/core/dim_customer.sql` — what is protected and how

## The one-paragraph version

Personal data is handled by three controls doing three different jobs.
**Minimisation** removes what we don't need — date of birth never leaves
staging, it becomes an age band; full postcode becomes the outward code.
**Pseudonymisation** lets analysts work without the raw value — a salted
SHA-256, with the salt in an environment variable and cleaning applied *before*
hashing. **Access control** governs who sees the raw value when they genuinely
need it — Snowflake dynamic data masking plus RBAC, so a service desk agent and
an analyst run the identical query against the identical column and get
different answers.

## The role model

| Role | Reads | Writes | Sees plaintext PII |
|---|---|---|---|
| `ATG_LOADER` | nothing | `RAW` only | n/a (writes it) |
| `ATG_TRANSFORMER` | `RAW` | everything it builds | yes (necessarily) |
| `ATG_ANALYST` | `MARTS` only | nothing | **no** |
| `ATG_PII_READER` | `MARTS` (via analyst) | nothing | **yes** |
| `ATG_VENUE_MANAGER_NORTH` | `MARTS`, 2 venues only | nothing | no |

`ATG_ANALYST` deliberately has **no grant on `RAW` or `STAGING`**. Plaintext
email exists in both. Without that exclusion, the masking policy on the mart
would be decorative.

`ATG_PII_READER` grants no object access of its own — it is purely an
entitlement that makes masking policies return the true value. Seeing customer
email addresses is therefore always a separate, conscious grant.

## Proving the controls work

```sql
-- Column-level: masking
use role atg_analyst;
select customer_email from atg_prod.marts.dim_customer limit 3;   -- a***@gmail.com
use role atg_pii_reader;
select customer_email from atg_prod.marts.dim_customer limit 3;   -- alice.brown42@gmail.com

-- Row-level: entitlement
use role atg_analyst;
select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;   -- 10
use role atg_venue_manager_north;
select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;   -- 2

-- Attachment: are the policies actually on the object?
select * from table(atg_prod.information_schema.policy_references(
    ref_entity_name => 'ATG_PROD.MARTS.DIM_CUSTOMER', ref_entity_domain => 'TABLE'));
```

## Data quality

| Kind | Where | Severity policy |
|---|---|---|
| Schema tests | `_*__models.yml` | error — keys, references, accepted values |
| Custom generic | `tests/generic/assert_columns_sum_to.sql` | error — the metric equals the sum of its parts |
| Singular | `tests/*.sql` | reconciliation and allocation: error; over-refunds: **warn** |
| Unit tests | `_intermediate__models.yml` | error — pure logic, no warehouse data |
| Source freshness | `_sources.yml` | warn 12h, error 36h on the box office feed |

**The severity rule:** error when the pipeline can't be trusted; warn when the
pipeline is fine and the world is messy. Warned failures go to
`dq_failures` via `store_failures` so exceptions stay visible instead of being
swallowed — or, worse, training people to ignore a red build.
