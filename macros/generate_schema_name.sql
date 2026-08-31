{#
    Custom schema naming.

    dbt's default behaviour is <target_schema>_<custom_schema>, which in
    production gives you ANALYTICS_MARTS instead of MARTS. That is fine for a
    developer sandbox but wrong for a production estate, where downstream
    consumers (Sigma, reverse ETL, ad-hoc SQL) hard-code schema names.

    Policy:
      prod   -> use the custom schema verbatim   (MARTS, STAGING, SNAPSHOTS)
      dev/ci -> prefix with the target schema    (DBT_RL_MARTS, PR_42_MARTS)

    This gives production stable, human-readable names while keeping every
    developer and every pull request fully isolated from one another.
#}
{% macro generate_schema_name(custom_schema_name, node) -%}

    {%- set default_schema = target.schema -%}

    {%- if custom_schema_name is none -%}
        {{ default_schema }}

    {%- elif target.name == 'prod' -%}
        {{ custom_schema_name | trim | upper }}

    {%- else -%}
        {{ default_schema }}_{{ custom_schema_name | trim }}

    {%- endif -%}

{%- endmacro %}
