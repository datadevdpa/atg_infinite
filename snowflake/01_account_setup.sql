/* ==========================================================================
   01 -- Account objects: warehouses, databases, schemas.

   Run as ACCOUNTADMIN, once. Everything in this file is idempotent, so it is
   safe to re-run: this is infrastructure-as-code, not a one-off script typed
   into a worksheet and then lost.

   THREE ENVIRONMENTS, THREE DATABASES
   -----------------------------------
   ATG_DEV   developers build here, into their own personal schemas
   ATG_CI    every pull request builds here, into a schema named for the PR
   ATG_PROD  the only database anything downstream is ever pointed at

   Separate databases rather than separate schemas in one database, because a
   database is the unit Snowflake lets you grant, clone and replicate. Cloning
   prod to dev for a realistic test is one statement; with everything in one
   database it is an afternoon.
   ========================================================================== */

use role accountadmin;

-- --------------------------------------------------------------------------
-- Warehouses. Sized separately because they do different jobs, and a single
-- shared warehouse means an analyst's runaway query slows the production
-- build. Separating them also makes cost attributable per workload.
-- --------------------------------------------------------------------------

create warehouse if not exists atg_transform_wh
    warehouse_size      = 'xsmall'
    auto_suspend        = 60          -- credits are billed per second; do not idle
    auto_resume         = true
    initially_suspended = true
    comment             = 'dbt transformations (dev and prod)';

create warehouse if not exists atg_ci_wh
    warehouse_size      = 'xsmall'
    auto_suspend        = 60
    auto_resume         = true
    initially_suspended = true
    comment             = 'Pull request CI builds. Separate so a slow CI run never delays production.';

create warehouse if not exists atg_bi_wh
    warehouse_size      = 'xsmall'
    auto_suspend        = 60
    auto_resume         = true
    initially_suspended = true
    statement_timeout_in_seconds = 300   -- a BI query that runs 5 minutes is a bug, not a report
    comment             = 'Sigma / BI query workload.';

-- --------------------------------------------------------------------------
-- Databases and schemas
-- --------------------------------------------------------------------------

create database if not exists atg_prod comment = 'Production analytics platform';
create database if not exists atg_dev  comment = 'Developer sandboxes';
create database if not exists atg_ci   comment = 'Ephemeral pull request builds';

-- RAW is the landing zone: source-shaped, untransformed, append-only.
-- Nothing but the EL job writes here and nothing but dbt reads here.
create schema if not exists atg_prod.raw        comment = 'Landing zone. Source-shaped, never modified in place.';
create schema if not exists atg_prod.staging    comment = 'Bronze: cleaned, deduplicated, one model per source table.';
create schema if not exists atg_prod.intermediate comment = 'Silver: business logic.';
create schema if not exists atg_prod.marts      comment = 'Gold: the dimensional model. The only schema BI is granted on.';
create schema if not exists atg_prod.snapshots  comment = 'SCD2 history.';
create schema if not exists atg_prod.governance comment = 'Masking policies, row access policies, entitlement tables.';
create schema if not exists atg_prod.dq_failures comment = 'Stored test failures, for investigation rather than alert fatigue.';

create schema if not exists atg_dev.raw;
create schema if not exists atg_dev.governance;
create schema if not exists atg_ci.raw;
create schema if not exists atg_ci.governance;

-- --------------------------------------------------------------------------
-- Resource monitor. On a trial account this is the difference between a
-- demo and an unpleasant surprise; on a real account it is the difference
-- between a budget and a hope.
-- --------------------------------------------------------------------------
create resource monitor if not exists atg_monthly_monitor
    with credit_quota = 100
    frequency = monthly
    start_timestamp = immediately
    triggers
        on 75  percent do notify
        on 90  percent do notify
        on 100 percent do suspend;

alter warehouse atg_transform_wh set resource_monitor = atg_monthly_monitor;
alter warehouse atg_ci_wh        set resource_monitor = atg_monthly_monitor;
alter warehouse atg_bi_wh        set resource_monitor = atg_monthly_monitor;
