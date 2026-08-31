/*
    A governance test, not a data quality test.

    It asserts that the email hash column in the served dimension actually
    contains hashes -- 64 hexadecimal characters -- and never something that
    looks like an email address.

    WHY THIS IS WORTH A TEST
    ------------------------
    The hashing lives in a macro. Macros get edited. A change that made
    hash_pii() fall through to returning its input would be a one-line diff,
    would break no other test in this suite, would produce a pipeline that
    runs green -- and would put plaintext email addresses into a column that
    every analyst can read and that no masking policy protects, because
    customer_email_hash is deliberately NOT masked.

    A control that nothing verifies is not a control, it is an intention. This
    test is the verification.
*/

select
    customer_key,
    customer_id,
    customer_email_hash

from {{ ref('dim_customer') }}
where customer_email_hash is not null
  and (
        -- an '@' in a hash means it is not a hash
        customer_email_hash like '%@%'
        -- SHA-256 hex is exactly 64 characters
        or length(customer_email_hash) != 64
        -- and only ever 0-9a-f
        or not regexp_like(customer_email_hash, '^[0-9a-f]{64}$')
      )
