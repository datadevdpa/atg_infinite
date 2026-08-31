/* ==========================================================================
   03 -- Dynamic data masking.

   WHAT A MASKING POLICY ACTUALLY IS
   ---------------------------------
   A function Snowflake evaluates at QUERY time, per column, that decides what
   the caller is allowed to see. The data on disk is unchanged. There is one
   copy of the table, one copy of the column, and one row per customer. What
   changes is the answer, depending on who asks.

   That property is the whole point. The alternative pattern -- maintaining a
   separate "safe" view or a redacted copy of the table for analysts -- always
   drifts: a column gets added to the real table and not the safe one, and the
   people who need the masked view end up querying the real table because the
   safe one is missing the field they need.

   Here, a service desk agent and an analyst run the identical query against
   the identical column and get different answers. Nothing to keep in sync.

   POLICY DESIGN
   -------------
   Partial masking, not blanket NULL, wherever it is safe. a***@gmail.com
   still lets an analyst see the domain distribution and spot that 40% of
   an acquisition cohort came from one corporate domain. Replacing the whole
   value with '***' destroys that for no additional protection -- the goal is
   to prevent identification of a person, not to prevent all analysis.

   Every policy has EXEMPT_OTHER_POLICIES = false and is written so that the
   default branch is the masked one. If a new role appears that nobody thought
   about, it sees the mask. Fail closed, never fail open.
   ========================================================================== */

use role accountadmin;
use schema atg_prod.governance;

-- --------------------------------------------------------------------------
-- Email. Partially masked: first character and the full domain survive.
-- --------------------------------------------------------------------------
create or replace masking policy mask_email as (val varchar) returns varchar ->
    case
        when current_role() in ('ATG_PII_READER', 'ACCOUNTADMIN', 'ATG_ADMIN')
            then val
        when val is null
            then null
        else
            left(val, 1) || '***@' || split_part(val, '@', 2)
    end
    comment = 'Customer email. Full value for ATG_PII_READER only; others see a***@domain.';

-- --------------------------------------------------------------------------
-- Names. No partial form is useful here and initials are still identifying
-- in combination with a postcode, so this one is blanket.
-- --------------------------------------------------------------------------
create or replace masking policy mask_name as (val varchar) returns varchar ->
    case
        when current_role() in ('ATG_PII_READER', 'ACCOUNTADMIN', 'ATG_ADMIN')
            then val
        else '***'
    end
    comment = 'Customer names. Redacted for all but ATG_PII_READER.';

-- --------------------------------------------------------------------------
-- Postcode district. Already minimised in staging (outward code only).
-- Masking reduces it further to the postcode AREA, which keeps regional
-- catchment analysis working -- "SW" is a useful fact, "SW1A" narrows to a
-- few streets.
-- --------------------------------------------------------------------------
create or replace masking policy mask_postcode as (val varchar) returns varchar ->
    case
        when current_role() in ('ATG_PII_READER', 'ACCOUNTADMIN', 'ATG_ADMIN')
            then val
        when val is null
            then null
        else regexp_substr(val, '^[A-Z]{1,2}')
    end
    comment = 'Outward postcode. Reduced to postcode area for non-PII roles.';

-- --------------------------------------------------------------------------
-- Phone. Last three digits retained: enough for a service desk agent to
-- confirm a number a caller reads out, not enough to dial.
-- --------------------------------------------------------------------------
create or replace masking policy mask_phone as (val varchar) returns varchar ->
    case
        when current_role() in ('ATG_PII_READER', 'ACCOUNTADMIN', 'ATG_ADMIN')
            then val
        when val is null
            then null
        else '*******' || right(val, 3)
    end
    comment = 'Customer phone. Last three digits only for non-PII roles.';

grant apply on masking policy mask_email    to role atg_transformer;
grant apply on masking policy mask_name     to role atg_transformer;
grant apply on masking policy mask_postcode to role atg_transformer;
grant apply on masking policy mask_phone    to role atg_transformer;

/* --------------------------------------------------------------------------
   ATTACHMENT
   ----------
   Policies are ATTACHED by dbt post-hooks (macros/apply_masking_policies.sql),
   not here. That is deliberate and it is the part most people get wrong.

   A dbt `table` materialisation REPLACES the object on every full run, and
   Snowflake drops column-level policy attachments along with the object it
   replaces. A policy attached by hand in Snowsight protects the table exactly
   until the next production build, and then stops -- with no error, no alert,
   and a column that still looks protected in the UI screenshot somebody took
   during the audit.

   Attaching in the post-hook means the protection is re-established as part
   of the same transaction that builds the table, it lives in the model file
   next to the column it protects, and it is reviewed in the same pull request.

   To verify attachment at any time:

     select * from table(atg_prod.information_schema.policy_references(
         ref_entity_name => 'ATG_PROD.MARTS.DIM_CUSTOMER',
         ref_entity_domain => 'TABLE'));
   -------------------------------------------------------------------------- */
