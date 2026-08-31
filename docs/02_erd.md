# Entity Relationship Diagram

## Gold layer — star schema

```mermaid
erDiagram
    DIM_DATE ||--o{ FCT_TICKET_REVENUE : "performance_date_key"
    DIM_DATE ||--o{ FCT_TICKET_REVENUE : "order_date_key"
    DIM_VENUE ||--o{ FCT_TICKET_REVENUE : "venue_key"
    DIM_PRODUCTION ||--o{ FCT_TICKET_REVENUE : "production_key"
    DIM_PERFORMANCE ||--o{ FCT_TICKET_REVENUE : "performance_key"
    DIM_PRICE_BAND ||--o{ FCT_TICKET_REVENUE : "price_band_key"
    DIM_CUSTOMER ||--o{ FCT_TICKET_REVENUE : "customer_key (point-in-time)"
    DIM_PROMOTION ||--o{ FCT_TICKET_REVENUE : "promotion_key"
    DIM_SALES_AGENT ||--o{ FCT_TICKET_REVENUE : "sales_agent_key"

    DIM_VENUE ||--o{ DIM_PERFORMANCE : "venue_key"
    DIM_PRODUCTION ||--o{ DIM_PERFORMANCE : "production_key"
    DIM_VENUE ||--o{ DIM_PRICE_BAND : "venue_id"

    FCT_TICKET_REVENUE ||--|| FCT_PERFORMANCE_REVENUE : "aggregates to"
    FCT_TICKET_REVENUE ||--|| FCT_CUSTOMER_LTV : "aggregates to"
    DIM_CUSTOMER ||--o{ FCT_CUSTOMER_LTV : "customer_key"

    FCT_TICKET_REVENUE {
        varchar ticket_key PK "surrogate, merge key"
        varchar ticket_id "degenerate dimension"
        varchar order_id "degenerate dimension"
        varchar performance_key FK
        varchar venue_key FK
        varchar production_key FK
        varchar price_band_key FK
        varchar customer_key FK "point-in-time SCD2"
        varchar promotion_key FK
        varchar sales_agent_key FK
        integer performance_date_key FK "cluster key"
        integer order_date_key FK
        integer face_value_pence "additive"
        integer discount_pence "additive"
        integer booking_fee_allocated_pence "additive"
        integer agent_commission_pence "additive"
        integer refund_amount_pence "additive"
        integer net_ticket_revenue_pence "THE METRIC, additive"
        integer tickets_sold "additive"
        integer seats_attended "additive"
        boolean is_revenue_eligible
        timestamp loaded_at "incremental watermark"
    }

    DIM_CUSTOMER {
        varchar customer_key PK "unique per VERSION"
        varchar customer_id "durable, NOT unique"
        varchar customer_email_hash "salted SHA-256"
        varchar customer_email "MASKED"
        varchar first_name "MASKED"
        varchar last_name "MASKED"
        varchar postcode_district "MASKED"
        varchar age_band "minimised from DOB"
        varchar membership_tier "the SCD2 driver"
        timestamp valid_from "SCD2"
        timestamp valid_to "SCD2"
        boolean is_current_version "SCD2"
    }

    DIM_PERFORMANCE {
        varchar performance_key PK
        varchar performance_id
        varchar venue_key FK
        varchar production_key FK
        integer performance_date_key FK
        date performance_date
        varchar performance_type "evening/matinee/preview/press_night"
        integer seats_available "NON-ADDITIVE: yield denominator"
        integer seating_capacity "NON-ADDITIVE"
        boolean is_cancelled
    }

    DIM_VENUE {
        varchar venue_key PK "CONTRACT ENFORCED"
        varchar venue_id
        varchar venue_name
        varchar city
        varchar region "row access policy column"
        integer seating_capacity
        varchar capacity_band
        boolean is_london
    }

    DIM_PRODUCTION {
        varchar production_key PK
        varchar production_id
        varchar production_title
        varchar genre
        varchar producer_name
        varchar engagement_type "touring/resident"
    }

    DIM_PRICE_BAND {
        varchar price_band_key PK
        varchar price_band_id
        varchar venue_id
        varchar price_band_name
        integer price_band_tier
        varchar price_band_group "premium/standard/value"
    }

    DIM_PROMOTION {
        varchar promotion_key PK
        varchar promo_code
        varchar promo_name
        varchar discount_mechanic
        number discount_value
    }

    DIM_SALES_AGENT {
        varchar sales_agent_key PK
        varchar agent_id
        varchar agent_name
        number commission_rate
        varchar commission_band
    }

    DIM_DATE {
        integer date_key PK
        date calendar_date
        integer financial_year "April-March"
        integer financial_period
        boolean is_panto_season
        boolean is_school_holiday
        boolean is_weekend
    }

    FCT_PERFORMANCE_REVENUE {
        varchar performance_key PK
        varchar venue_key FK
        varchar production_key FK
        integer performance_date_key FK
        integer tickets_sold
        integer seats_available "non-additive"
        number net_ticket_revenue_gbp
        number yield_per_available_seat_gbp "DERIVED"
        number occupancy_pct "DERIVED"
        number discount_rate_pct "DERIVED"
    }

    FCT_CUSTOMER_LTV {
        varchar customer_ltv_key PK
        varchar customer_id
        varchar customer_key FK
        date acquisition_cohort_month "fixed at first purchase"
        number lifetime_net_revenue_gbp
        integer orders_placed
        boolean is_repeat_booker
        boolean is_lapsed
        varchar value_tier
    }
```

## Reading this diagram in the interview

Three things to point at, in this order:

1. **The grain.** `FCT_TICKET_REVENUE` is one row per ticket. Everything else
   is either a conformed dimension hanging off it, or an aggregate of it.

2. **The point-in-time join.** `DIM_CUSTOMER` is the only Type 2 dimension.
   `customer_key` is unique per *version*, which is why the fact joins on it
   with a validity-window predicate rather than on `customer_id`. This is where
   most star schemas get subtly wrong.

3. **The non-additive columns.** `seats_available` sits on `DIM_PERFORMANCE`,
   not on the fact. It is a characteristic of the performance, and summing it
   across tickets would multiply it by the number of tickets sold. It is the
   denominator of yield, which is why `FCT_PERFORMANCE_REVENUE` exists — yield
   is a ratio of sums, and it has exactly one valid grain.

## Source-to-target lineage

```mermaid
flowchart LR
    subgraph RAW["RAW (bronze)"]
        BO1[bo_orders]
        BO2[bo_order_lines]
        BO3[bo_refunds]
        CAT1[cat_venues]
        CAT2[cat_productions]
        CAT3[cat_performances]
        CAT4[cat_price_bands]
        CAT5[cat_sales_agents]
        CRM1[crm_customers]
        CRM2[crm_promotions]
    end

    subgraph STG["STAGING — dedup, recast, hash PII"]
        S1[stg_box_office__orders]
        S2[stg_box_office__order_lines]
        S3[stg_box_office__refunds]
        S4[stg_catalogue__*]
        S5[stg_crm__customers]
        S6[stg_crm__promotions]
    end

    subgraph SNAP["SNAPSHOT"]
        SN1[scd_crm_customers<br/>SCD Type 2]
    end

    subgraph INT["INTERMEDIATE — business logic"]
        I1[int_orders__enriched]
        I2[int_refunds__by_ticket]
        I3[int_ticket_lines__fee_allocated<br/>largest-remainder allocation]
        I4[int_ticket_revenue__components<br/>NET TICKET REVENUE]
    end

    subgraph MART["MARTS — gold"]
        D1[dim_customer<br/>SCD2 + MASKED]
        D2[dim_venue / production /<br/>performance / price_band /<br/>promotion / sales_agent / date]
        F1[fct_ticket_revenue<br/>INCREMENTAL merge]
        F2[fct_performance_revenue]
        F3[fct_customer_ltv]
    end

    BO1 --> S1
    BO2 --> S2
    BO3 --> S3
    CAT1 & CAT2 & CAT3 & CAT4 & CAT5 --> S4
    CRM1 --> S5
    CRM2 --> S6

    S5 --> SN1 --> D1
    S1 & S6 & S4 --> I1
    S3 --> I2
    S2 & I1 --> I3
    I1 & I2 & I3 --> I4
    S4 --> D2
    I4 & D1 & D2 --> F1
    F1 --> F2
    F1 & D1 --> F3
    F2 & F3 --> SIGMA[Sigma dashboards<br/>declared as dbt exposures]
```
