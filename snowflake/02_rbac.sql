/* ==========================================================================
   02 -- Role-based access control.

   THE MODEL: FUNCTIONAL ROLES ON TOP OF ACCESS ROLES
   --------------------------------------------------
   Snowflake's own recommended pattern, and the reason for it is simple.

   ACCESS roles own privileges on objects  (atg_prod_marts_read)
   FUNCTIONAL roles describe a job         (atg_analyst, atg_transformer)

   Functional roles are granted access roles. People are granted functional
   roles. Nobody is ever granted a privilege directly.

   Why bother with two layers? Because the alternative -- granting privileges
   straight to job roles -- means that adding a schema requires touching every
   role that should see it, and after a year nobody can answer "what can an
   analyst actually read". With access roles, the privilege is defined once on
   the object and the job role composition becomes a readable list.

   THE ROLES
   ---------
   atg_loader      the EL job. Writes RAW. Cannot read marts.
   atg_transformer dbt. Reads RAW, owns everything it builds.
   atg_analyst     Sigma and humans. Reads MARTS only. Sees MASKED PII.
   atg_pii_reader  a narrow entitlement, granted to very few people, that
                   unmasks personal data. Deliberately NOT part of the
                   analyst role -- it is an addition, requested and approved
                   separately, so that seeing customer email addresses is
                   always a conscious act.
   ========================================================================== */

use role useradmin;

create role if not exists atg_loader       comment = 'EL job. Write-only into RAW.';
create role if not exists atg_transformer  comment = 'dbt. Reads RAW, builds every other schema.';
create role if not exists atg_analyst      comment = 'BI and analysts. Reads MARTS. PII is masked.';
create role if not exists atg_pii_reader   comment = 'Narrow entitlement to unmask personal data. Granted sparingly and separately.';

-- Environment-scoped transformer roles, so a mistake in dev cannot touch prod.
create role if not exists transformer_dev  comment = 'dbt, developer sandbox.';
create role if not exists transformer_ci   comment = 'dbt, pull request builds.';
create role if not exists transformer_prod comment = 'dbt, production runs. Used only by the scheduler.';

use role securityadmin;

-- Role hierarchy.
--
-- DIRECTION MATTERS, and getting it backwards is a classic mistake:
--   GRANT ROLE a TO ROLE b   means  b INHERITS a's privileges.
--
-- So the environment roles inherit from ATG_TRANSFORMER (which holds the
-- object privileges on ATG_PROD), not the other way round. Granting
-- TRANSFORMER_PROD *to* ATG_TRANSFORMER would give the parent the child's
-- privileges and leave TRANSFORMER_PROD unable to so much as use a warehouse.
grant role atg_transformer  to role transformer_prod;

grant role atg_loader       to role sysadmin;
grant role atg_transformer  to role sysadmin;
grant role atg_analyst      to role sysadmin;
grant role atg_pii_reader   to role sysadmin;
grant role transformer_dev  to role sysadmin;
grant role transformer_ci   to role sysadmin;
grant role transformer_prod to role sysadmin;

-- --------------------------------------------------------------------------
-- Warehouse usage
-- --------------------------------------------------------------------------
use role accountadmin;

grant usage on warehouse atg_transform_wh to role atg_transformer;
grant usage on warehouse atg_transform_wh to role atg_loader;
grant usage on warehouse atg_transform_wh to role transformer_dev;
grant usage on warehouse atg_ci_wh        to role transformer_ci;
grant usage on warehouse atg_bi_wh        to role atg_analyst;

-- --------------------------------------------------------------------------
-- The loader writes RAW and can read nothing else. If the EL credential is
-- ever compromised, the blast radius is the landing zone, not the customer
-- dimension.
-- --------------------------------------------------------------------------
grant usage on database atg_prod                        to role atg_loader;
grant usage on schema   atg_prod.raw                    to role atg_loader;
grant create table on schema atg_prod.raw               to role atg_loader;
grant create stage on schema atg_prod.raw               to role atg_loader;
-- A bulk load needs all three object types, not just the table: the STAGE to
-- put files on, and the FILE FORMAT that tells COPY how to parse them.
-- Omitting this is an easy privilege to miss, because it only surfaces the
-- first time somebody actually runs the load rather than when the role is
-- created.
grant create file format on schema atg_prod.raw         to role atg_loader;
grant insert, update, delete, select on all tables in schema atg_prod.raw    to role atg_loader;
grant insert, update, delete, select on future tables in schema atg_prod.raw to role atg_loader;

-- --------------------------------------------------------------------------
-- The transformer reads RAW and owns what it builds.
-- --------------------------------------------------------------------------
grant usage on database atg_prod                                             to role atg_transformer;
grant usage on all schemas in database atg_prod                              to role atg_transformer;
grant usage on future schemas in database atg_prod                           to role atg_transformer;
grant select on all tables in schema atg_prod.raw                            to role atg_transformer;
grant usage on all file formats in schema atg_prod.raw                       to role atg_transformer;
grant usage on future file formats in schema atg_prod.raw                    to role atg_transformer;
grant select on future tables in schema atg_prod.raw                         to role atg_transformer;
grant create table, create view on schema atg_prod.staging                   to role atg_transformer;
grant create table, create view on schema atg_prod.intermediate              to role atg_transformer;
grant create table, create view on schema atg_prod.marts                     to role atg_transformer;
grant create table, create view on schema atg_prod.snapshots                 to role atg_transformer;
grant create table, create view on schema atg_prod.dq_failures               to role atg_transformer;

-- The transformer must be able to ATTACH policies (the post-hooks) but must
-- NOT be able to create, alter or drop them. Applying a control and defining
-- a control are different privileges held by different people -- otherwise
-- the pipeline that is supposed to enforce the policy can also weaken it.
grant usage on schema atg_prod.governance                                    to role atg_transformer;
grant apply masking policy on account                                        to role atg_transformer;
grant apply row access policy on account                                     to role atg_transformer;

grant usage on database atg_dev  to role transformer_dev;
grant usage on database atg_ci   to role transformer_ci;
grant all on database atg_dev    to role transformer_dev;
grant all on database atg_ci     to role transformer_ci;

-- --------------------------------------------------------------------------
-- The analyst reads the gold layer and nothing else.
--
-- Note what is deliberately absent: no grant on RAW, STAGING or INTERMEDIATE.
-- Unmasked personal data exists in RAW and STAGING. An analyst who could read
-- staging could read plaintext email regardless of any masking policy applied
-- to the mart -- the policy would be, in effect, decorative.
-- Masking without access control is not a control.
-- --------------------------------------------------------------------------
grant usage on database atg_prod                                             to role atg_analyst;
grant usage on schema atg_prod.marts                                         to role atg_analyst;
grant select on all tables in schema atg_prod.marts                          to role atg_analyst;
grant select on future tables in schema atg_prod.marts                       to role atg_analyst;
grant select on all views in schema atg_prod.marts                           to role atg_analyst;
grant select on future views in schema atg_prod.marts                        to role atg_analyst;

-- --------------------------------------------------------------------------
-- The PII reader is an ADDITION to the analyst role, never a replacement.
-- It grants no object access of its own; its only effect is that masking
-- policies return the true value when it is in the session's role hierarchy.
-- --------------------------------------------------------------------------
grant role atg_analyst to role atg_pii_reader;

-- --------------------------------------------------------------------------
-- Service users. Key-pair authentication, not passwords: nothing to phish,
-- nothing to type on a shared screen, rotation is one ALTER USER.
-- --------------------------------------------------------------------------
use role useradmin;

create user if not exists svc_dbt_prod
    default_role      = transformer_prod
    default_warehouse = atg_transform_wh
    type              = service
    comment           = 'dbt production runs. Key-pair auth only.';

create user if not exists svc_sigma
    default_role      = atg_analyst
    default_warehouse = atg_bi_wh
    type              = service
    comment           = 'Sigma BI connection. Reads MARTS as ATG_ANALYST, so it sees masked PII.';

use role securityadmin;
grant role transformer_prod to user svc_dbt_prod;
grant role atg_analyst      to user svc_sigma;

/*
    Set the public key AFTER generating a key pair -- see 06_keypair_auth.md.

        alter user svc_dbt_prod set rsa_public_key = 'MIIBIjANBg...';

    The private key never enters this repository, is never pasted into a chat,
    and is never shown on a screen share.
*/

