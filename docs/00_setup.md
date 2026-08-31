# Setup — from zero to a working demo

Work through this in order. Steps 1–6 must be done well before the interview;
step 7 is the pre-flight check to run on the morning.

Your Snowflake account identifier is **`JONCJGD-FR82058`**
(from `https://app.snowflake.com/joncjgd/fr82058/`).

---

## 1 · Local environment

```bash
cd ~/atg/Interview_Prep_IL/atg-revenue-platform

python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt

dbt --version          # expect dbt-core 1.9.x and dbt-snowflake 1.9.x
```

---

## 2 · Check your Snowflake edition

Dynamic data masking and row access policies require **Enterprise Edition or
above**. Trials are normally Enterprise, but confirm before building anything
on top of it:

```sql
select system$get_snowflake_platform_info();
-- or: Snowsight → Admin → Accounts → your account → Edition
```

If it says **Standard**, the governance pillar changes shape. You would then:
- keep hashing and RBAC (both work on Standard),
- replace masking policies with **secure views** that apply `CASE
  current_role()` logic,
- and say exactly that in the interview — *"masking policies need Enterprise;
  on Standard the equivalent control is a secure view, here's how I'd do it."*
  Knowing the constraint is itself a good answer.

---

## 3 · Credentials

**Key-pair authentication is strongly preferred** — it avoids MFA prompts
mid-demo (which will otherwise interrupt a live `dbt run`), there is no
password that can be shoulder-surfed on a screen share, and it is a governance
point in its own right.

```bash
# Generate an unencrypted key pair (unencrypted so no passphrase prompt mid-demo)
mkdir -p ~/.snowflake && cd ~/.snowflake
openssl genrsa 2048 | openssl pkcs8 -topk8 -inform PEM -out atg_key.p8 -nocrypt
openssl rsa -in atg_key.p8 -pubout -out atg_key.pub
chmod 600 atg_key.p8

# Print the public key body for the ALTER USER statement
grep -v "^-----" atg_key.pub | tr -d '\n'; echo
```

In Snowsight:

```sql
use role accountadmin;
alter user <YOUR_USERNAME> set rsa_public_key = '<paste the body here>';
```

Then set your environment. Put this in `~/.zshrc` so it survives a terminal
restart:

```bash
export SNOWFLAKE_ACCOUNT='JONCJGD-FR82058'
export SNOWFLAKE_USER='<your snowflake username>'
export SNOWFLAKE_PRIVATE_KEY_PATH="$HOME/.snowflake/atg_key.p8"
export SNOWFLAKE_ROLE='ACCOUNTADMIN'
export SNOWFLAKE_WAREHOUSE='ATG_TRANSFORM_WH'
export SNOWFLAKE_DATABASE='ATG_PROD'
export DBT_USER_PREFIX='rl'
export PII_HASH_SALT='<any long random string — keep it out of the repo>'
```

> **Password fallback**, if key-pair gives you trouble and time is short: set
> `SNOWFLAKE_PASSWORD` instead and swap `private_key_path` for `password` in
> the profile. Test a full `dbt run` well in advance — if MFA prompts appear,
> go back to key-pair.

Install the dbt profile:

```bash
mkdir -p ~/.dbt
cp profiles.yml.example ~/.dbt/profiles.yml
```

Then edit `~/.dbt/profiles.yml`: for the demo, point the **`dev`** target at
`database: ATG_PROD`, `role: ACCOUNTADMIN`, `schema: analytics`. You are one
person on a trial account — the three-environment split is the *design*, and
you should explain it as such, but running the demo through `dev` against
`ATG_PROD` avoids needing three sets of credentials on the day.

---

## 4 · Build the Snowflake account objects

Run these in a Snowsight worksheet, **in order**, as `ACCOUNTADMIN`:

```
snowflake/01_account_setup.sql        warehouses, databases, schemas
snowflake/02_rbac.sql                 roles and grants
snowflake/03_masking_policies.sql     masking policies
snowflake/04_row_access_policies.sql  row access policy + entitlement table
snowflake/05_raw_tables.sql           the landing zone
```

`05_raw_tables.sql` starts with `use role atg_loader;`. If that role cannot
create in `ATG_PROD.RAW` on your trial, change it to `use role accountadmin;`
and carry on — the RBAC design is still what you present.

---

## 5 · Generate and load the data

**Run this natively on your Mac**, not in any container — it is CPU-heavy.

```bash
source .venv/bin/activate

# ~2 minutes. Writes gzipped CSVs to data/raw/
make generate

# Upload + COPY INTO. Time depends on your upload speed — allow 5-15 minutes.
make load
```

Verify:

```sql
select 'bo_order_lines' as t, count(*) from atg_prod.raw.bo_order_lines
union all select 'bo_orders', count(*) from atg_prod.raw.bo_orders
union all select 'crm_customers', count(*) from atg_prod.raw.crm_customers
union all select 'cat_performances', count(*) from atg_prod.raw.cat_performances;
```

If the load is uncomfortably slow, regenerate smaller and reload:

```bash
python scripts/generate_source_data.py --mode initial --venues 5 --out data/raw
```

Five venues still demonstrates everything; only the row count changes.

---

## 6 · Build the platform

```bash
dbt deps
dbt debug                 # must be green before anything else
dbt snapshot              # SCD2 baseline — MUST run before the first build
dbt build                 # models + tests
dbt docs generate
```

Expect the first full build to take a few minutes on an XS warehouse.

Then wire up governance on the built objects:

```sql
-- Entitlement rows for the row access policy demo
insert into atg_prod.governance.role_venue_entitlement (role_name, venue_key)
select 'ATG_VENUE_MANAGER_NORTH', venue_key
from atg_prod.marts.dim_venue
where venue_name in ('Manchester Palace Theatre', 'Manchester Opera House');

-- Grant yourself the PII role so you can demo the masking switch
use role securityadmin;
grant role atg_pii_reader to user <YOUR_USERNAME>;
grant role atg_analyst    to user <YOUR_USERNAME>;
grant role atg_venue_manager_north to user <YOUR_USERNAME>;
```

Confirm the masking actually attached:

```sql
select * from table(atg_prod.information_schema.policy_references(
    ref_entity_name => 'ATG_PROD.MARTS.DIM_CUSTOMER',
    ref_entity_domain => 'TABLE'));
```

> Note: the post-hooks only fire on the `prod` and `ci` targets. If you are
> demoing through the `dev` target, either add `'dev'` to the target list in
> `macros/apply_masking_policies.sql` and `apply_row_access_policy.sql`, or
> attach the policies once by hand in Snowsight. **Do this before the day** —
> the role-switch demo is your strongest governance evidence.

---

## 7 · Pre-flight, on the morning

```bash
cd ~/atg/Interview_Prep_IL/atg-revenue-platform
source .venv/bin/activate

dbt debug                            # connection green
dbt docs generate                    # lineage graph ready to show
open target/index.html

# Warm the warehouse so nothing pauses on stage
# (in Snowsight)  alter warehouse atg_transform_wh resume;
```

Rehearse `make demo-incremental` **at least once the night before**, then
regenerate the initial data so the demo batch is unused:

```bash
make generate && make load && dbt build
```

Checklist:

- [ ] `dbt debug` green
- [ ] `dbt build` completes clean
- [ ] `make demo-incremental` rehearsed end to end
- [ ] Role-switch masking demo works in Snowsight
- [ ] Sigma dashboard loads and is not asking for re-auth
- [ ] A pull request open on GitHub with a green CI run
- [ ] `dbt docs` lineage graph open in a tab
- [ ] No credentials, `.env` or `profiles.yml` visible in any window
