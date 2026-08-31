{#
    Deduplicate a relation on a natural key, keeping the most recently loaded
    version of each record.

    Why this exists
    ---------------
    The box office feed is at-least-once, not exactly-once. A network retry or
    a replayed batch re-delivers rows that are already landed. If you do not
    handle this, every revenue figure in the platform is inflated by roughly
    1.5% and nobody notices until finance does.

    Why QUALIFY rather than a self-join or a CTE with a row_number filter:
    it is a single pass, Snowflake pushes it down efficiently, and it reads as
    one statement instead of three.

    Usage:
        {{ deduplicate(
             relation=source('box_office', 'bo_order_lines'),
             partition_by='ticket_id',
             order_by='_loaded_at desc, _batch_id desc'
        ) }}
#}
{% macro deduplicate(relation, partition_by, order_by='_loaded_at desc') -%}

    select *
    from {{ relation }}
    qualify row_number() over (
        partition by {{ partition_by }}
        order by {{ order_by }}
    ) = 1

{%- endmacro %}
