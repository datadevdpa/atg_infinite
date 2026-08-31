{#
    Restrict how much history a developer build scans.

    A full build of the ticket fact is ~4 million rows. Iterating on a model
    should not cost a full scan every time, and it should not cost warehouse
    credits that a trial account does not have. In dev we look at the most
    recent N days only; in CI and prod we look at everything.

    Deliberately a WHERE clause on the source rather than a LIMIT: a LIMIT gives
    you an arbitrary, non-deterministic slice that can hide join fan-out bugs.
    A date window gives you a coherent, self-consistent subset of the business.
#}
{% macro limit_data_in_dev(column_name, days=120) -%}
    {%- if target.name == 'dev' and not flags.FULL_REFRESH -%}
        where {{ column_name }} >= dateadd('day', -{{ days }}, current_date())
    {%- endif -%}
{%- endmacro %}
