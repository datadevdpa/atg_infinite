{#
    Attach a Snowflake dynamic data masking policy to one column.

    THE PROBLEM THIS SOLVES
    -----------------------
    A dbt `table` materialisation replaces the object. When Snowflake replaces
    an object, every column-level masking policy attached to it goes with it.
    So a policy applied by hand in Snowsight protects the table right up until
    the next production run, and then silently stops. The column still looks
    fine. The data is no longer protected. Nobody gets an alert.

    So the policy attachment has to be part of the build, not a one-off action.
    This macro runs as a post-hook on any model that carries personal data.

    ONE STATEMENT PER CALL, deliberately.
    dbt renders a post-hook as a single SQL statement. A macro that returned a
    list of statements would be stringified into the hook and fail. So the hook
    config lists one call per protected column -- more verbose, but each
    statement is independently visible in the run log, which is exactly what
    you want when auditing whether a control actually fired.

    FORCE is what makes it idempotent: it replaces any policy already on the
    column rather than erroring, so the hook is safe on both a full rebuild and
    an incremental run.

    THE ALTERNATIVE, AND WHY I DIDN'T TAKE IT
    -----------------------------------------
    Snowflake also supports tag-based masking: attach a policy to a TAG once,
    then tag columns, and the policy follows the tag. More elegant, and what I
    would use on a mature platform with a governance team maintaining the tag
    taxonomy. I did not use it here because column tags are ALSO lost when the
    object is replaced, so it moves the problem rather than removing it --
    unless you tag at schema level, which then applies the policy to every
    column of that data type, including ones that are not PII.

    The explicit post-hook is less elegant and more honest: the protection is
    visible in the model file, next to the column it protects, and it is
    reviewed in the same pull request as the column itself.
#}
{% macro apply_masking_policy(column_name, policy_name) -%}

    {%- if target.name not in ('prod', 'ci') -%}
        {#- Developer sandboxes build from the same masked sources, so there is
            nothing to protect. Skipping keeps dev runs fast. -#}
        select 1 as masking_skipped_in_dev
    {%- else -%}
        alter table {{ this }}
            modify column {{ column_name }}
            set masking policy {{ target.database }}.governance.{{ policy_name }} force
    {%- endif -%}

{%- endmacro %}
