/* ==========================================================================
   04 -- Row access policy: regional entitlement.

   MASKING CONTROLS WHICH COLUMNS YOU SEE. THIS CONTROLS WHICH ROWS.

   The requirement is ordinary and comes up on every regional business: the
   venue director at Bristol Hippodrome should see Bristol's numbers. The
   group commercial team should see everything. Neither should have to
   remember to add a WHERE clause, and neither should be able to remove one.

   WHY A POLICY RATHER THAN A VIEW PER REGION
   ------------------------------------------
   Because filtered views multiply. Ten venues in four regions becomes four
   views per fact table, and then somebody adds a fact table and creates three
   of the four. The policy is defined once and attached to the table; every
   query against that table -- from Sigma, from a worksheet, from a Python
   notebook, from a path nobody anticipated -- is filtered, because the filter
   lives on the object rather than on the route to it.

   ENTITLEMENTS AS DATA, NOT AS DDL
   --------------------------------
   The policy reads a mapping table. Onboarding a new regional analyst is an
   INSERT, reviewed and approved by the data owner. It is not a schema change,
   it does not need an engineer, and it leaves an audit trail in a table you
   can query rather than in a DDL history nobody reads.
   ========================================================================== */

use role accountadmin;
use schema atg_prod.governance;

-- --------------------------------------------------------------------------
-- Entitlement mapping. One row per (role, venue) pair the role may see.
-- --------------------------------------------------------------------------
create table if not exists role_venue_entitlement (
    role_name       varchar(100)  not null,
    venue_key       varchar(32)   not null,
    granted_by      varchar(100)  default current_user(),
    granted_at      timestamp_ntz default current_timestamp(),
    constraint pk_role_venue primary key (role_name, venue_key)
)
comment = 'Which roles may see which venues. Read by the venue_region_access policy.';

-- --------------------------------------------------------------------------
-- The policy.
--
-- Reads as: unrestricted roles see everything; any other role sees a venue
-- only if an explicit entitlement row exists. A role with no rows in the
-- mapping table sees NOTHING, which is the correct default -- a
-- misconfiguration should show an empty dashboard, not the whole estate.
-- --------------------------------------------------------------------------
create or replace row access policy venue_region_access
    as (venue_key varchar) returns boolean ->

        -- Group-level roles are unrestricted.
        current_role() in ('ACCOUNTADMIN', 'ATG_ADMIN', 'ATG_TRANSFORMER',
                           'TRANSFORMER_PROD', 'TRANSFORMER_CI', 'ATG_ANALYST')

        -- Everyone else is restricted to their entitled venues.
        or exists (
            select 1
            from atg_prod.governance.role_venue_entitlement as e
            where e.role_name = current_role()
              and e.venue_key = venue_key
        )

    comment = 'Restricts fact rows to the venues a role is entitled to see.';

grant apply on row access policy venue_region_access to role atg_transformer;

-- --------------------------------------------------------------------------
-- Example: a regional role, entitled to the two Manchester houses only.
-- Created here so the control can be demonstrated end to end rather than
-- described.
-- --------------------------------------------------------------------------
use role useradmin;
create role if not exists atg_venue_manager_north
    comment = 'Regional venue management, North West. Sees Manchester venues only.';

use role securityadmin;
grant usage on database atg_prod                        to role atg_venue_manager_north;
grant usage on schema atg_prod.marts                    to role atg_venue_manager_north;
grant select on all tables in schema atg_prod.marts     to role atg_venue_manager_north;
grant select on future tables in schema atg_prod.marts  to role atg_venue_manager_north;
grant usage on warehouse atg_bi_wh                      to role atg_venue_manager_north;

/*
   Populate the entitlement AFTER dim_venue has been built, since it needs the
   surrogate keys:

       insert into atg_prod.governance.role_venue_entitlement (role_name, venue_key)
       select 'ATG_VENUE_MANAGER_NORTH', venue_key
       from atg_prod.marts.dim_venue
       where venue_name in ('Manchester Palace Theatre', 'Manchester Opera House');

   Then, to prove the control works rather than assert that it does:

       use role atg_analyst;
       select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;   -- 10

       use role atg_venue_manager_north;
       select count(distinct venue_key) from atg_prod.marts.fct_ticket_revenue;   -- 2

   Same table. Same query. Different answer. That is the demonstration.
*/
