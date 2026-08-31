{{ config(materialized='table', tags=['dimensional']) }}

/*
    Conformed date dimension.

    Generated rather than sourced, because the business needs attributes no
    source system has: financial period (ATG's year runs April to March),
    school holidays, and pantomime season -- which is not a joke, it is the
    single largest revenue event in UK regional theatre and every year-on-year
    comparison has to line up against it.

    A date dimension also removes date_trunc() and dayname() from every
    downstream query, which is where inconsistent week-start definitions creep
    in and two dashboards start disagreeing about which week it is.
*/

with spine as (

    {{ dbt_utils.date_spine(
        datepart="day",
        start_date="cast('2023-01-01' as date)",
        end_date="cast('2027-01-01' as date)"
    ) }}

),

final as (

    select
        cast(to_char(date_day, 'YYYYMMDD') as integer)    as date_key,
        date_day                                          as calendar_date,

        year(date_day)                                    as calendar_year,
        quarter(date_day)                                 as calendar_quarter,
        month(date_day)                                   as calendar_month,
        monthname(date_day)                               as calendar_month_name,
        weekofyear(date_day)                              as calendar_week,
        dayofmonth(date_day)                              as day_of_month,
        dayofweekiso(date_day)                            as day_of_week,
        dayname(date_day)                                 as day_name,

        date_trunc('month', date_day)                     as month_start_date,
        date_trunc('quarter', date_day)                   as quarter_start_date,
        date_trunc('week', date_day)                      as week_start_date,

        -- Financial year runs 1 April to 31 March.
        case
            when month(date_day) >= 4 then year(date_day)
            else year(date_day) - 1
        end                                               as financial_year,
        case
            when month(date_day) >= 4 then month(date_day) - 3
            else month(date_day) + 9
        end                                               as financial_period,

        dayofweekiso(date_day) in (5, 6, 7)               as is_weekend,

        -- Pantomime season. Distorts December and January so severely that a
        -- like-for-like comparison that ignores it is meaningless.
        (month(date_day) = 12)
            or (month(date_day) = 1 and dayofmonth(date_day) <= 15)
                                                          as is_panto_season,

        -- Rough school holiday windows, which drive matinee demand.
        case
            when month(date_day) in (7, 8) then true
            when month(date_day) = 12 and dayofmonth(date_day) >= 18 then true
            when month(date_day) = 1 and dayofmonth(date_day) <= 3 then true
            when month(date_day) = 4 and dayofmonth(date_day) between 1 and 14 then true
            else false
        end                                               as is_school_holiday

    from spine

)

select * from final
