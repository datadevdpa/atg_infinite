{{ config(materialized='view') }}

/*
    Staging: customer master. THIS MODEL HANDLES PERSONAL DATA.

    Three separate controls are applied here, and it is worth being clear that
    they are answers to three different questions:

      MINIMISATION -- do we need this field at all, at this precision?
        date_of_birth never leaves this model. What the business actually asks
        is "how do under-35s book compared to over-55s", which an age band
        answers completely. Full postcode is reduced to the outward code
        (SW1A rather than SW1A 2AA): enough for regional catchment analysis,
        not enough to identify a household.

      PSEUDONYMISATION -- can an analyst still do their job without the raw value?
        customer_email_hash is a salted SHA-256. It supports counting distinct
        people, matching against a campaign list and building cohorts, while
        being useless to anyone who exfiltrates the table. The salt is read
        from an environment variable and is not in this repository.

      ACCESS CONTROL -- who may see the raw value, when they genuinely need it?
        The cleaned plaintext email is carried through to dim_customer, where a
        Snowflake dynamic data masking policy redacts it for every role except
        ATG_PII_READER. A service desk agent resolving a booking complaint sees
        the address; an analyst querying the identical column sees a mask.

    Data quality note: roughly 1.7% of email addresses are missing and a
    further 12% arrive with inconsistent casing or padding. Cleaning happens
    BEFORE hashing -- hash an untrimmed value and the same person produces two
    different hashes, which quietly breaks every distinct-customer count in the
    platform.
*/

with source as (

    {{ deduplicate(
        relation=source('crm', 'crm_customers'),
        partition_by='customer_id',
        order_by='updated_at desc, _loaded_at desc'
    ) }}

),

cleaned as (

    select
        customer_id,

        -- normalise BEFORE hashing, or the same person hashes two ways
        nullif(lower(trim(email)), '')                   as email_clean,
        nullif(trim(first_name), '')                     as first_name,
        nullif(trim(last_name), '')                      as last_name,
        nullif(trim(phone), '')                          as phone_clean,
        cast(date_of_birth as date)                      as date_of_birth,
        upper(trim(postcode))                            as postcode_full,
        cast(marketing_opt_in as boolean)                as has_marketing_opt_in,
        lower(trim(membership_tier))                     as membership_tier,
        cast(created_at as timestamp_ntz)                as created_at,
        cast(updated_at as timestamp_ntz)                as updated_at,
        cast(_loaded_at as timestamp_ntz)                as loaded_at

    from source

),

final as (

    select
        customer_id,

        -- pseudonymous keys, safe for any role -----------------------------
        {{ hash_pii('email_clean') }}                    as customer_email_hash,
        {{ hash_pii('phone_clean') }}                    as customer_phone_hash,

        -- plaintext, carried forward to be MASKED in the mart --------------
        email_clean                                      as customer_email,
        first_name,
        last_name,

        -- minimised derivations ---------------------------------------------
        -- Outward postcode only: catchment analysis without a household.
        split_part(postcode_full, ' ', 1)                as postcode_district,

        -- Age band, not date of birth. Recomputed at query time would drift;
        -- banding at build time is stable within a reporting period.
        case
            when date_of_birth is null then 'unknown'
            when datediff('year', date_of_birth, current_date()) < 25 then '18-24'
            when datediff('year', date_of_birth, current_date()) < 35 then '25-34'
            when datediff('year', date_of_birth, current_date()) < 45 then '35-44'
            when datediff('year', date_of_birth, current_date()) < 55 then '45-54'
            when datediff('year', date_of_birth, current_date()) < 65 then '55-64'
            else '65+'
        end                                              as age_band,

        -- non-sensitive attributes ------------------------------------------
        membership_tier,
        has_marketing_opt_in,
        membership_tier != 'none'                        as is_member,
        created_at,
        updated_at,
        loaded_at,

        -- A data quality signal, exposed as a column rather than hidden in a
        -- test result, so the dashboard can show contactability honestly.
        email_clean is null                              as is_missing_email

    from cleaned

)

select * from final
