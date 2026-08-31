/* ==========================================================================
   06 -- Grant the operating roles to the human running the platform.

   RUN THIS LAST, after 01-05.

   It is separate from 02_rbac.sql for a simple reason: ATG_VENUE_MANAGER_NORTH
   is created in 04, so this grant cannot succeed until 04 has run. Splitting
   it out keeps every script runnable top-to-bottom without an error, which is
   the whole point of scripting infrastructure rather than clicking it.

   WHY YOU NEED THESE ROLES
   -----------------------
   The governance demo works by switching role and re-running the identical
   query. You cannot switch to a role you have not been granted, so without
   this file the strongest live evidence in the whole session is unavailable.

     ATG_ANALYST              what Sigma connects as -- sees MASKED personal data
     ATG_PII_READER           the narrow entitlement -- sees the true values
     ATG_VENUE_MANAGER_NORTH  regional role -- sees 2 venues, not 10
     TRANSFORMER_PROD         least-privilege role dbt could run as
   ========================================================================== */

use role securityadmin;

grant role transformer_prod          to user rlakkireddy;
grant role atg_analyst               to user rlakkireddy;
grant role atg_pii_reader            to user rlakkireddy;
grant role atg_venue_manager_north   to user rlakkireddy;

-- Confirm. Expect all four listed.
show grants to user rlakkireddy;
