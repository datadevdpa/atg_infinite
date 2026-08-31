/* ==========================================================================
   07 -- Prepare the Snowflake user Sigma connects as.

   THE POINT OF THIS FILE, IN ONE LINE:
   Sigma must connect as ATG_ANALYST, not as ACCOUNTADMIN.

   Why it matters enough to be its own script: the role Sigma connects with is
   what makes the governance story real rather than theoretical. Connected as
   ATG_ANALYST, the BI tool physically cannot see plaintext personal data --
   the masking policy returns a redacted value to it, and it has no grant on
   RAW or STAGING where the plaintext lives. You can prove that live by
   showing a customer email rendering as a***@gmail.com in a Sigma table.

   Connect as ACCOUNTADMIN and all of that evidence evaporates, because the
   admin role is exempt from every policy you built.

   AUTHENTICATION NOTE
   -------------------
   Snowflake will not allow password authentication for a user with
   TYPE = SERVICE. Sigma's Snowflake connector supports both key-pair and
   password, so pick one:

     Option A (preferred) -- keep TYPE = SERVICE and use key-pair.
     Option B (faster)    -- switch to TYPE = LEGACY_SERVICE and set a
                             password. LEGACY_SERVICE is exempt from the MFA
                             requirement that applies to human users, so there
                             is no prompt to interrupt a dashboard refresh.

   Either is defensible. Option B is here because a trial account and a
   90-minute demo are not the place to debug key formats.
   ========================================================================== */

use role accountadmin;

-- ---- Option B: password auth for the Sigma service user -------------------
alter user svc_sigma set type = legacy_service;
alter user svc_sigma set
    default_role      = atg_analyst
    default_warehouse = atg_bi_wh
    must_change_password = false;

-- Set a password. Generate one, paste it here, then paste the same value into
-- Sigma. Do NOT commit it and do NOT leave this statement on screen.
-- alter user svc_sigma set password = '<generated>';

-- ---- Option A: key-pair instead -------------------------------------------
-- alter user svc_sigma set type = service;
-- alter user svc_sigma set rsa_public_key = '<public key body>';

-- ---- Confirm the role really is restricted --------------------------------
-- Expect: MARTS only. No grant on RAW or STAGING, which is what stops an
-- analyst simply reading the unmasked source and bypassing the policy.
show grants to role atg_analyst;
