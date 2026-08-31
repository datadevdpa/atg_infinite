{#
    Attach a Snowflake row access policy to a table.

    Same lifecycle problem as masking policies: replacing the object drops the
    policy, so attachment belongs in the build.

    BUT THERE IS A SECOND PROBLEM HERE THAT MASKING DOES NOT HAVE.

    A table may carry only ONE row access policy, and ALTER TABLE ... ADD ROW
    ACCESS POLICY errors if one is already attached. There is no FORCE keyword
    for it. On a `table` materialisation you get away with it, because the
    object is replaced each run and comes back bare -- but fct_ticket_revenue
    is INCREMENTAL. On the second run the table is not replaced, the policy is
    still attached, and a naive ADD fails the build.

    Hence `drop_first`: emit DROP ALL ROW ACCESS POLICIES as its own hook
    statement before the ADD. Dropping when none is attached is a no-op, so the
    pair is idempotent on a first run, a rebuild and an incremental run alike.

    This is exactly the class of bug that only appears on the second run --
    which is why the incremental model gets exercised twice in CI rather than
    once.
#}
{% macro drop_row_access_policies() -%}

    {%- if target.name not in ('prod', 'ci') -%}
        select 1 as row_access_skipped_in_dev
    {%- else -%}
        alter table {{ this }} drop all row access policies
    {%- endif -%}

{%- endmacro %}


{% macro apply_row_access_policy(policy_name, on_columns) -%}

    {%- if target.name not in ('prod', 'ci') -%}
        select 1 as row_access_skipped_in_dev
    {%- else -%}
        alter table {{ this }}
            add row access policy {{ target.database }}.governance.{{ policy_name }}
            on ({{ on_columns | join(', ') }})
    {%- endif -%}

{%- endmacro %}
