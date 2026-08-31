{% snapshot scd_crm_customers %}

{#
    =======================================================================
    SCD Type 2 history for the customer master.

    WHY A SNAPSHOT IS NECESSARY HERE
    --------------------------------
    The CRM delivers current state only. When a customer upgrades from
    'friend' to 'patron', the source row is overwritten and the previous
    tier is gone forever. Without this snapshot, a question as ordinary as
    "what did patrons spend LAST year, when they were patrons" cannot be
    answered -- every historic booking would be attributed to whatever tier
    the customer happens to hold today.

    That failure mode is quiet and expensive: the numbers look plausible,
    they are just wrong, and they get worse the longer the platform runs.

    STRATEGY: timestamp, NOT check
    ------------------------------
    The source provides a trustworthy updated_at that moves whenever a
    record genuinely changes. The timestamp strategy compares one column
    per row rather than hashing a wide column list, which on a 120k-row
    dimension is meaningfully cheaper and, more importantly, does not
    create a spurious new version every time somebody adds a column to the
    source.

    I would switch to `check` with an explicit column list if updated_at
    were unreliable -- some CRMs touch it on every batch whether or not the
    record changed, which produces a new SCD2 version every single day and
    a dimension that grows without carrying any information.

    invalidate_hard_deletes: a customer exercising their right to erasure
    disappears from the source entirely. Without this they would remain
    open-ended in the dimension forever, which is both wrong and a
    compliance problem.
    =======================================================================
#}

{{
    config(
        target_schema='snapshots',
        unique_key='customer_id',
        strategy='timestamp',
        updated_at='updated_at',
        invalidate_hard_deletes=True,
        tags=['scd2', 'pii']
    )
}}

select
    customer_id,
    customer_email_hash,
    customer_phone_hash,
    customer_email,
    first_name,
    last_name,
    postcode_district,
    age_band,
    membership_tier,
    has_marketing_opt_in,
    is_member,
    is_missing_email,
    created_at,
    updated_at

from {{ ref('stg_crm__customers') }}

{% endsnapshot %}
