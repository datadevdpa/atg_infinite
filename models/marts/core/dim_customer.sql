{{
    config(
        materialized='table',
        tags=['dimensional', 'pii'],
        post_hook=[
            "{{ apply_masking_policy('customer_email',     'mask_email') }}",
            "{{ apply_masking_policy('first_name',         'mask_name') }}",
            "{{ apply_masking_policy('last_name',          'mask_name') }}",
            "{{ apply_masking_policy('postcode_district',  'mask_postcode') }}",
            "{{ grant_select_to_analysts() }}"
        ]
    )
}}

/*
    ===========================================================================
    Customer dimension -- SCD Type 2, and the platform's only served PII.

    HISTORY
    -------
    Built directly on the snapshot, so every version of a customer record is
    retained with the window during which it was true. A booking made in
    March 2024 joins to the customer as they were in March 2024, not as they
    are today. Membership tier is the attribute that makes this matter: it is
    the thing the marketing team segments on, and it is the thing that changes.

    Joining on customer_id alone would give you a fan-out across every historic
    version. The fact therefore joins on the surrogate customer_key, which is
    unique per version, and the correct version is selected at load time by
    the validity window. That is the whole reason surrogate keys exist.

    PROTECTION
    ----------
    Four columns are personal data, and each is protected by a Snowflake
    dynamic data masking policy attached by the post-hook above:

        customer_email       -> mask_email      (a***@domain.com)
        first_name           -> mask_name       (***)
        last_name            -> mask_name       (***)
        postcode_district    -> mask_postcode   (first character only)

    A policy shows the true value to ATG_PII_READER and ATG_ADMIN, and the
    masked value to everybody else -- including ATG_ANALYST, which is the role
    Sigma connects as. Same table, same column, same query, different answer
    depending on who is asking. Nothing has to be duplicated into a "safe"
    copy of the table, which is the pattern this replaces and which always
    drifts out of sync.

    Note what is NOT here: date_of_birth never leaves staging, and the full
    postcode never leaves staging. Masking a column you did not need to store
    is a weaker control than not storing it. The strongest form of data
    protection remains not having the data.
    ===========================================================================
*/

with snapshotted as (

    select * from {{ ref('scd_crm_customers') }}

),

final as (

    select
        -- Surrogate key is per VERSION, not per customer. This is what makes
        -- the point-in-time join to the fact table correct.
        {{ dbt_utils.generate_surrogate_key(['customer_id', 'dbt_valid_from']) }}
                                                          as customer_key,

        -- Durable key: the same person across all their versions. Use this to
        -- count distinct customers; use customer_key to join facts.
        customer_id,

        -- pseudonymous, safe for every role ---------------------------------
        customer_email_hash,
        customer_phone_hash,

        -- PERSONAL DATA -- masked by policy for all but ATG_PII_READER ------
        customer_email,
        first_name,
        last_name,
        postcode_district,

        -- minimised / non-sensitive attributes ------------------------------
        age_band,
        membership_tier,
        is_member,
        has_marketing_opt_in,
        is_missing_email,
        created_at                                        as customer_created_at,

        -- ---- SCD2 validity window ------------------------------------------
        dbt_valid_from                                    as valid_from,
        coalesce(dbt_valid_to, cast('9999-12-31' as timestamp_ntz))
                                                          as valid_to,
        dbt_valid_to is null                              as is_current_version

    from snapshotted

    union all

    -- Unknown member, for guest checkout. Roughly 0.3% of orders carry a
    -- customer_id with no CRM record at all. Those are real sales with real
    -- revenue: they must land somewhere, and dropping them would understate
    -- revenue by a small, permanent, unexplained amount.
    select
        '-1'                                              as customer_key,
        'UNKNOWN'                                         as customer_id,
        null, null, null, null, null, null,
        'unknown'                                         as age_band,
        'none'                                            as membership_tier,
        false                                             as is_member,
        false                                             as has_marketing_opt_in,
        true                                              as is_missing_email,
        null                                              as customer_created_at,
        cast('1900-01-01' as timestamp_ntz)               as valid_from,
        cast('9999-12-31' as timestamp_ntz)               as valid_to,
        true                                              as is_current_version

)

select * from final
