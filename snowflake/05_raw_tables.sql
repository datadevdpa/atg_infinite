/* ==========================================================================
   05 -- The landing zone.

   RAW is source-shaped on purpose. Column names, types and oddities are kept
   exactly as the source system emits them, including the underscore-prefixed
   ingestion metadata. No cleaning, no renaming, no "small improvements".

   The reason is recoverability. If a transformation turns out to be wrong six
   months from now, RAW still holds what actually arrived and the fix is a
   rebuild. If RAW had been cleaned on the way in, the original is gone and
   the mistake is permanent.

   Everything is VARCHAR-tolerant where the source is untrustworthy, and cast
   explicitly in staging. A COPY that fails at 3am because one row had a
   malformed timestamp is a worse outcome than a NULL that a test catches at
   3:05am.
   ========================================================================== */

use role atg_loader;
use schema atg_prod.raw;

-- --------------------------------------------------------------------------
-- File format and internal stage for the EL load.
-- --------------------------------------------------------------------------
create file format if not exists ff_csv_gz
    type                         = csv
    field_delimiter              = ','
    skip_header                  = 1
    field_optionally_enclosed_by = '"'
    null_if                      = ('', 'NULL', 'null', 'None', 'nan')
    empty_field_as_null          = true
    compression                  = gzip
    date_format                  = 'AUTO'
    timestamp_format             = 'AUTO'
    error_on_column_count_mismatch = false;

create stage if not exists atg_landing_stage
    file_format = ff_csv_gz
    comment     = 'Internal stage for box office / CRM / catalogue extracts.';

-- --------------------------------------------------------------------------
-- BOX OFFICE
-- --------------------------------------------------------------------------
create table if not exists bo_orders (
    order_id            varchar(30),
    customer_id         varchar(30),
    performance_id      varchar(30),
    order_ts            timestamp_ntz,
    channel             varchar(30),
    agent_id            varchar(20),
    payment_method      varchar(30),
    promo_code          varchar(40),
    ticket_count        integer,
    booking_fee_pence   integer,
    order_status        varchar(20),
    currency_code       varchar(3),
    _loaded_at          timestamp_ntz,
    _batch_id           varchar(40)
) comment = 'Box office order headers. At-least-once delivery.';

create table if not exists bo_order_lines (
    ticket_id           varchar(30),
    order_id            varchar(30),
    performance_id      varchar(30),
    price_band_id       varchar(20),
    seat_row            varchar(5),
    seat_number         integer,
    face_value_pence    integer,
    discount_pence      integer,
    ticket_status       varchar(20),
    issued_ts           timestamp_ntz,
    _loaded_at          timestamp_ntz,
    _batch_id           varchar(40)
) comment = 'Ticket lines. CONTAINS DUPLICATES by design -- deduplicated in staging.';

create table if not exists bo_refunds (
    refund_id           varchar(30),
    ticket_id           varchar(30),
    order_id            varchar(30),
    refund_ts           timestamp_ntz,
    refund_amount_pence integer,
    refund_reason       varchar(40),
    _loaded_at          timestamp_ntz,
    _batch_id           varchar(40)
) comment = 'Refunds. Arrive days or weeks after the sale they relate to.';

-- --------------------------------------------------------------------------
-- CATALOGUE
-- --------------------------------------------------------------------------
create table if not exists cat_venues (
    venue_id            varchar(20),
    venue_name          varchar(120),
    city                varchar(80),
    region              varchar(80),
    seating_capacity    integer,
    ownership_type      varchar(20),
    opened_year         integer,
    _loaded_at          timestamp_ntz
);

create table if not exists cat_productions (
    production_id       varchar(20),
    production_title    varchar(200),
    genre               varchar(40),
    producer            varchar(120),
    is_touring          boolean,
    _loaded_at          timestamp_ntz
);

create table if not exists cat_performances (
    performance_id      varchar(30),
    production_id       varchar(20),
    venue_id            varchar(20),
    performance_ts      timestamp_ntz,
    performance_type    varchar(30),
    seats_available     integer,
    is_cancelled        boolean,
    _loaded_at          timestamp_ntz
);

create table if not exists cat_price_bands (
    price_band_id       varchar(20),
    venue_id            varchar(20),
    band_name           varchar(60),
    band_tier           integer,
    standard_price_pence integer,
    _loaded_at          timestamp_ntz
);

create table if not exists cat_sales_agents (
    agent_id            varchar(20),
    agent_name          varchar(120),
    commission_rate     number(6, 4),
    _loaded_at          timestamp_ntz
);

-- --------------------------------------------------------------------------
-- CRM -- CONTAINS PERSONAL DATA.
--
-- Note that RAW holds plaintext PII, and that this is correct: it is what the
-- source sent, and the landing zone must be faithful. The protection at this
-- layer is ACCESS, not transformation -- only ATG_LOADER and ATG_TRANSFORMER
-- can read this schema, and ATG_ANALYST has no grant on it at all.
-- Pseudonymisation happens in staging, masking on the served dimension.
-- --------------------------------------------------------------------------
create table if not exists crm_customers (
    customer_id         varchar(30),
    first_name          varchar(80),
    last_name           varchar(80),
    email               varchar(200),
    phone               varchar(30),
    date_of_birth       date,
    postcode            varchar(12),
    marketing_opt_in    boolean,
    membership_tier     varchar(30),
    created_at          timestamp_ntz,
    updated_at          timestamp_ntz,
    _loaded_at          timestamp_ntz
) comment = 'CONTAINS PERSONAL DATA. No BI role has any grant on this schema.';

create table if not exists crm_promotions (
    promo_code          varchar(40),
    promo_name          varchar(120),
    discount_type       varchar(20),
    discount_value      number(10, 2),
    valid_from          date,
    valid_to            date,
    _loaded_at          timestamp_ntz
);
