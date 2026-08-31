{% test assert_columns_sum_to(model, column_name, add_columns, subtract_columns=[], tolerance=0) %}

{#
    Custom generic test: assert that a derived column is exactly the sum of
    its stated components, less its stated deductions.

    WHY WRITE A CUSTOM TEST RATHER THAN A SINGULAR ONE
    --------------------------------------------------
    Because this assertion is needed in more than one place and the shape of
    it never changes -- only the column list does. A singular test would mean
    copying the same CASE/HAVING logic into a new file every time a derived
    measure is added, and copies drift.

    More importantly, it turns "the metric is internally consistent" into a
    declarative property stated in YAML next to the column, where a reviewer
    reading the model can see it. That is the difference between a test suite
    that documents intent and one that merely runs.

    tolerance: normally 0. Money should reconcile exactly. A non-zero
    tolerance is available for genuinely non-exact cases (currency
    conversion), but using it on a same-currency sum is a smell.

    Usage:
        data_tests:
          - assert_columns_sum_to:
              add_columns: ['gross_receipts_pence']
              subtract_columns: ['agent_commission_pence', 'refund_amount_pence']
#}

with validation as (

    select
        {{ column_name }}                                      as actual_value,

        (
            {% for col in add_columns %}
                coalesce({{ col }}, 0){% if not loop.last %} + {% endif %}
            {% endfor %}
            {% for col in subtract_columns %}
                - coalesce({{ col }}, 0)
            {% endfor %}
        )                                                      as expected_value,

        *

    from {{ model }}

)

select *
from validation
where abs(actual_value - expected_value) > {{ tolerance }}

{% endtest %}
