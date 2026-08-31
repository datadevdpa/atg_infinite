/*
    The defining property of a Type 2 dimension: at any moment, exactly ONE
    version of each customer is current.

    WHY THIS IS THE MOST IMPORTANT TEST ON THE DIMENSION
    ----------------------------------------------------
    If a customer has two rows with is_current_version = true, their validity
    windows overlap. Every point-in-time join in fct_ticket_revenue then
    matches both rows, the fact fans out, and that customer's revenue is
    counted twice.

    What makes it dangerous is how quietly it fails. The build succeeds. The
    dashboard renders. Total revenue is simply a little too high, by an amount
    that depends on how many customers happen to be affected -- so it drifts,
    and it never rounds to a number anyone recognises as wrong.

    Overlapping windows come from a handful of causes, all of them real:
    a source that touches updated_at without changing anything, a snapshot run
    twice concurrently, or a unique_key that is not actually unique in the
    source. This test does not care which -- it asserts the invariant.

    IMPLEMENTATION NOTE
    -------------------
    This was originally a dbt_utils.expression_is_true test using
    `group_by_columns`. That argument was removed in dbt_utils 1.2, so it is
    written as a singular test instead. Arguably clearer this way: the failing
    rows returned ARE the offending customers, ready to investigate, rather
    than a boolean.
*/

select
    customer_id,
    count(*) as current_version_count

from {{ ref('dim_customer') }}
where is_current_version
group by customer_id
having count(*) > 1
