{#
    Irreversibly hash a piece of personal data.

    Two distinct controls protect PII in this platform, and they do different
    jobs. It is worth being precise about which is which:

      1. HASHING (this macro), applied in staging.
         Produces a stable pseudonymous key. Analysts can still count distinct
         customers, join across systems and build cohorts, but cannot recover
         the underlying email address from the warehouse at all. The salt lives
         in an environment variable, never in the repository -- an unsalted
         hash of an email address is trivially reversible with a rainbow table,
         which is a mistake I have seen shipped more than once.

      2. MASKING (Snowflake dynamic data masking), applied on the marts.
         The plaintext value is still stored, but it is only visible to a role
         that is entitled to see it. This is what lets a service desk agent look
         up a real booking while an analyst sees a redacted value in the exact
         same column of the exact same table.

    Hashing alone loses legitimate business capability; masking alone leaves
    plaintext in the warehouse. The combination is what you actually want.
#}
{% macro hash_pii(column_name) -%}
    case
        when {{ column_name }} is null or trim({{ column_name }}) = '' then null
        else sha2(lower(trim({{ column_name }})) || '{{ env_var("PII_HASH_SALT", "local-dev-salt-not-for-prod") }}', 256)
    end
{%- endmacro %}
