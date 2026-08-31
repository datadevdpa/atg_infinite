{#
    The source systems store money as integer minor units (pence). We keep it
    that way through staging and intermediate so that every intermediate sum is
    exact integer arithmetic, and only convert to a decimal at the very last
    step in the marts.

    Doing arithmetic in floats and rounding at the end is how a revenue figure
    ends up 8p out and a whole afternoon disappears.
#}
{% macro pence_to_pounds(column_name) -%}
    round({{ column_name }} / 100.0, 2)
{%- endmacro %}


{% macro pounds_column(column_name, alias) -%}
    cast({{ pence_to_pounds(column_name) }} as number(18, 2)) as {{ alias }}
{%- endmacro %}
