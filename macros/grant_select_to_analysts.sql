{#
    Post-hook run after every mart model is built.

    Grants are applied by the pipeline, not by hand in the UI. If a grant is
    applied manually it will be silently lost the next time the object is
    replaced by a full refresh, and someone's dashboard breaks on a Monday.
    Making the grant part of the build makes it reproducible and reviewable.
#}
{% macro grant_select_to_analysts() -%}

    {%- if target.name in ('prod', 'ci') -%}
        grant select on {{ this }} to role ATG_ANALYST;
    {%- endif -%}

{%- endmacro %}
