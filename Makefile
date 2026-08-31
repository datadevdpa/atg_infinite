# ===========================================================================
# Everything anybody needs to do with this project, in one place.
#
# The point of a Makefile here is not laziness -- it is that the commands in
# a runbook and the commands people actually type should be the same
# commands. When they diverge, the runbook is fiction.
# ===========================================================================

.PHONY: help setup generate load build test docs demo-incremental demo-scd2 \
        demo-masking lint clean full-refresh fresh

help:
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

# --- setup -----------------------------------------------------------------
setup:  ## Create the virtualenv and install everything
	python3 -m venv .venv
	.venv/bin/pip install --upgrade pip
	.venv/bin/pip install -r requirements.txt
	.venv/bin/dbt deps
	@echo "\nNow: cp profiles.yml.example ~/.dbt/profiles.yml and set your env vars."

# --- data ------------------------------------------------------------------
generate:  ## Generate the synthetic source extracts
	python scripts/generate_source_data.py --mode initial --out data/raw

load:  ## Land the extracts into Snowflake RAW
	python scripts/load_to_snowflake.py --mode initial --data-dir data/raw

# --- build -----------------------------------------------------------------
build:  ## Build and test everything, snapshots included, in DAG order
	# NOT `dbt snapshot && dbt build`. This snapshot reads a staging MODEL
	# (stg_crm__customers), not a source directly, so running it first fails
	# on a clean warehouse -- the view it selects from does not exist yet.
	# `dbt build` runs seeds, models, snapshots and tests in dependency order,
	# which is exactly what is wanted: staging view -> snapshot -> dimension.
	dbt build

full-refresh:  ## Rebuild incremental models from scratch
	dbt build --full-refresh

test:  ## Run every test (data tests and unit tests)
	dbt test

unit:  ## Run only the unit tests -- fast, no warehouse data needed
	dbt test --select "test_type:unit"

lint:  ## Lint all models
	sqlfluff lint models/ --config .sqlfluff

fix:  ## Auto-fix what sqlfluff can
	sqlfluff fix models/ --config .sqlfluff

docs:  ## Generate and serve the documentation site + lineage graph
	dbt docs generate
	dbt docs serve --port 8081

fresh:  ## Check source freshness
	dbt source freshness

clean:  ## Remove build artefacts
	dbt clean

# ===========================================================================
# DEMO TARGETS -- the live sequences, so they are typed identically every
# time and cannot be fumbled under pressure.
# ===========================================================================

demo-incremental:  ## Land a new day of sales and show the incremental pick-up
	@echo "\n=== 1. Rows before ==="
	dbt show --inline "select count(*) as rows_before, max(loaded_at) as watermark from {{ ref('fct_ticket_revenue') }}"
	@echo "\n=== 2. Generating and landing a new batch ==="
	python scripts/generate_source_data.py --mode incremental --batch-date 2025-11-01 --out data/raw
	python scripts/load_to_snowflake.py --mode incremental --batch-date 2025-11-01 --data-dir data/raw
	@echo "\n=== 3. Incremental run -- note how few rows are scanned ==="
	dbt run --select fct_ticket_revenue
	@echo "\n=== 4. Rows after ==="
	dbt show --inline "select count(*) as rows_after, max(loaded_at) as watermark from {{ ref('fct_ticket_revenue') }}"
	@echo "\n=== 5. Prove nothing double-counted ==="
	dbt test --select fct_ticket_revenue

demo-scd2:  ## Show SCD2 capturing a membership tier change
	@echo "\n=== Versions before ==="
	dbt show --inline "select count(*) as total_versions, count(distinct customer_id) as customers from {{ ref('scd_crm_customers') }}"
	dbt snapshot
	@echo "\n=== Versions after -- the delta is the changes the source made ==="
	dbt show --inline "select count(*) as total_versions, count(distinct customer_id) as customers from {{ ref('scd_crm_customers') }}"
	@echo "\n=== A customer with history ==="
	dbt show --inline "select customer_id, membership_tier, valid_from, valid_to, is_current_version from {{ ref('dim_customer') }} where customer_id in (select customer_id from {{ ref('dim_customer') }} group by 1 having count(*) > 1 limit 1) order by valid_from"

demo-reconcile:  ## Prove the headline number ties back to raw source
	dbt test --select assert_ntr_reconciles_to_source assert_booking_fee_allocation_is_exact
