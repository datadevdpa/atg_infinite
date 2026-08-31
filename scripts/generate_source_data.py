#!/usr/bin/env python3
"""
Synthetic box office source data generator.
=================================================================

Produces the landing-zone (RAW) extracts for three notional source systems:

    CATALOGUE  - venues, productions, performances, price bands, sales agents
    CRM        - customers (PII), promotions
    BOX_OFFICE - orders, order lines (tickets), refunds

The data is deliberately *imperfect*. Real box office feeds are, and a pipeline
that has never had to cope with a duplicate is a pipeline nobody should trust.
Planted defects, each of which a downstream layer is built to handle:

  1. Duplicate order lines      - same ticket re-delivered by the source with a
                                  later _loaded_at. Handled by dedup in staging.
  2. Late-arriving facts        - rows whose _loaded_at is days after the event
                                  timestamp. Handled by the incremental lookback.
  3. Orphan customer references - orders whose customer_id is absent from CRM
                                  (guest checkout). Handled by an unknown-member
                                  row in the dimension, not by dropping revenue.
  4. Dirty PII                  - mixed case, padded, and missing email values.
  5. Zero-value tickets         - comps and house seats recorded at zero.
  6. Over-refunds               - refund exceeding the ticket face value. NOT
                                  silently fixed: surfaced by a warn-severity test.

Usage
-----
    python scripts/generate_source_data.py --mode initial
    python scripts/generate_source_data.py --mode incremental --batch-date 2025-09-01

`initial` writes the full history. `incremental` writes a delta batch used to
demonstrate incremental model behaviour and SCD2 change capture live.
"""
from __future__ import annotations

import argparse
import os
from datetime import date, datetime, timedelta

import numpy as np
import pandas as pd

from reference_data import (
    VENUES, PRODUCTIONS, PRICE_BANDS, SALES_AGENTS, PROMOTIONS,
    FIRST_NAMES, LAST_NAMES, POSTCODE_AREAS,
)

# --------------------------------------------------------------------------
# Tunables
# --------------------------------------------------------------------------
N_CUSTOMERS = 120_000
N_VENUES = 10                        # size of the modelled estate (of 24 available)
HISTORY_START = date(2024, 4, 1)
HISTORY_END = date(2025, 8, 31)      # last date tickets were sold in the initial load
BOOKING_HORIZON_DAYS = 240           # how far ahead the box office sells

# The default date for an incremental demo batch.
#
# It must be later than the initial load's maximum _loaded_at, and that is NOT
# simply HISTORY_END. Refunds arrive up to 45 days after the ticket they
# relate to, so the last ingestion timestamp in the initial load is roughly six
# weeks past the final sale. A batch stamped earlier than that watermark is
# filtered out by the incremental predicate and silently never lands.
INCREMENTAL_BATCH_DATE = date(2025, 11, 1)

DUPLICATE_RATE = 0.015
GUEST_CHECKOUT_RATE = 0.003
LATE_ARRIVAL_RATE = 0.020
REFUND_RATE = 0.031
COMP_TICKET_RATE = 0.004

CHANNELS = ["web", "mobile_app", "box_office", "phone", "agent"]
CHANNEL_WEIGHTS = [0.46, 0.22, 0.13, 0.07, 0.12]
BOOKING_FEE_BY_CHANNEL = {           # pence, per ticket
    "web": 285, "mobile_app": 285, "box_office": 0, "phone": 350, "agent": 195,
}
PERF_TYPE_MULT = {
    "evening": 1.00, "matinee": 0.82, "preview": 0.75, "press_night": 1.10,
}
MEMBERSHIP_TIERS = ["none", "friend", "supporter", "patron"]
MEMBERSHIP_WEIGHTS = [0.71, 0.18, 0.08, 0.03]


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
def _ts_series(days_array, rng, hour_low=8, hour_high=23):
    """Turn an array of date offsets into realistic timestamps."""
    secs = rng.integers(hour_low * 3600, hour_high * 3600, size=len(days_array))
    base = pd.Timestamp(HISTORY_START)
    return (base
            + pd.to_timedelta(np.asarray(days_array, dtype="int64"), unit="D")
            + pd.to_timedelta(secs, unit="s"))


def _round_to_50p(pence: np.ndarray) -> np.ndarray:
    return (np.round(pence / 50.0) * 50).astype(np.int64)


# --------------------------------------------------------------------------
# Dimension-like sources (CATALOGUE)
# --------------------------------------------------------------------------
def build_catalogue(rng, load_ts):
    venues = pd.DataFrame(
        VENUES, columns=["venue_name", "city", "region", "seating_capacity", "ownership_type", "opened_year"]
    )
    venues = venues.iloc[:N_VENUES].copy()
    venues.insert(0, "venue_id", [f"VEN{i:03d}" for i in range(1, len(venues) + 1)])
    # A venue's base price scales with prestige: London and large houses cost more.
    venues["base_price_pence"] = (
        2200
        + (venues["region"] == "London") * 1500
        + (venues["seating_capacity"] / 3.0).astype(int)
    )
    venues["_loaded_at"] = load_ts

    bands = []
    for _, v in venues.iterrows():
        for band_name, tier, mult in PRICE_BANDS:
            bands.append({
                "price_band_id": f"PB{len(bands) + 1:05d}",
                "venue_id": v["venue_id"],
                "band_name": band_name,
                "band_tier": tier,
                "standard_price_pence": _round_to_50p(np.array([v["base_price_pence"] * mult]))[0],
                "seat_share": mult,
                "_loaded_at": load_ts,
            })
    price_bands = pd.DataFrame(bands)
    # Normalise seat_share into a real per-venue allocation of the house.
    price_bands["seat_share"] = price_bands.groupby("venue_id")["seat_share"].transform(
        lambda s: (1.0 / s) / (1.0 / s).sum()
    )

    productions = pd.DataFrame(PRODUCTIONS, columns=["production_title", "genre", "producer", "is_touring"])
    productions.insert(0, "production_id", [f"PRD{i:03d}" for i in range(1, len(productions) + 1)])
    productions["popularity"] = rng.beta(2.6, 2.0, size=len(productions))
    productions["_loaded_at"] = load_ts

    agents = pd.DataFrame(SALES_AGENTS, columns=["agent_name", "commission_rate"])
    agents.insert(0, "agent_id", [f"AGT{i:02d}" for i in range(1, len(agents) + 1)])
    agents["_loaded_at"] = load_ts

    return venues, price_bands, productions, agents


def build_performances(rng, venues, productions, load_ts):
    """Fill each venue's calendar with bookings.

    Generated from the *venue* side, not the production side. A real theatre is
    booked as a sequence: a production takes the house for a run of weeks, the
    house goes dark for a few days while the next one gets in, then the cycle
    repeats. Modelling it this way is what makes venue utilisation, seasonality
    and the touring pattern come out looking like a real estate rather than a
    random scatter of shows.
    """
    rows = []
    perf_no = 0
    total_days = (HISTORY_END - HISTORY_START).days + BOOKING_HORIZON_DAYS

    prod_ids = productions["production_id"].values
    is_touring = dict(zip(prod_ids, productions["is_touring"].values))
    popularity = dict(zip(prod_ids, productions["popularity"].values))

    touring_ids = [p for p in prod_ids if is_touring[p]]
    # A non-touring production sits down at exactly one house for a long run.
    resident_of = {}
    for p in prod_ids:
        if not is_touring[p]:
            resident_of[p] = rng.choice(venues["venue_id"].values)

    # Mon-Sat evenings, plus Wed and Sat matinees. Dark on Sunday.
    WEEK_PATTERN = [
        (0, "evening"), (1, "evening"), (2, "matinee"), (2, "evening"),
        (3, "evening"), (4, "evening"), (5, "matinee"), (5, "evening"),
    ]

    for _, v in venues.iterrows():
        venue_id = v["venue_id"]
        residents = [p for p, vid in resident_of.items() if vid == venue_id]
        bookable = touring_ids + residents
        cursor = int(rng.integers(0, 14))

        while cursor < total_days:
            prod_id = rng.choice(bookable)
            if is_touring[prod_id]:
                run_weeks = int(rng.integers(1, 5))
            else:
                run_weeks = int(rng.integers(10, 34))

            for week in range(run_weeks):
                week_start = cursor + week * 7
                if week_start > total_days:
                    break
                for dow, perf_type in WEEK_PATTERN:
                    day_offset = week_start + dow
                    if day_offset > total_days:
                        continue
                    ptype = perf_type
                    if week == 0 and dow <= 1:
                        ptype = "preview"
                    elif week == 0 and dow == 2 and perf_type == "evening":
                        ptype = "press_night"
                    perf_no += 1
                    rows.append({
                        "performance_id": f"PERF{perf_no:07d}",
                        "production_id": prod_id,
                        "venue_id": venue_id,
                        "day_offset": day_offset,
                        "performance_type": ptype,
                        "popularity": popularity[prod_id],
                    })

            # Get-out and fit-up: the house is dark between engagements.
            cursor += run_weeks * 7 + int(rng.integers(2, 12))

    perf = pd.DataFrame(rows)
    hours = np.where(perf["performance_type"] == "matinee", 14, 19)
    perf["performance_ts"] = (
        pd.Timestamp(HISTORY_START)
        + pd.to_timedelta(perf["day_offset"].to_numpy(dtype="int64"), unit="D")
        + pd.to_timedelta(hours * 3600 + 1800, unit="s")
    )
    perf = perf.merge(venues[["venue_id", "seating_capacity", "base_price_pence"]], on="venue_id", how="left")
    # A handful of performances are cancelled outright (snow, illness, strikes).
    perf["is_cancelled"] = rng.random(len(perf)) < 0.004
    # Seats available is capacity minus house seats and production holds.
    perf["seats_available"] = (perf["seating_capacity"] * rng.uniform(0.92, 0.99, len(perf))).astype(int)
    perf["_loaded_at"] = load_ts
    return perf


# --------------------------------------------------------------------------
# CRM
# --------------------------------------------------------------------------
def build_customers(rng, n, load_ts, id_offset=0):
    first = rng.choice(FIRST_NAMES, size=n)
    last = rng.choice(LAST_NAMES, size=n)
    idx = np.arange(id_offset + 1, id_offset + n + 1)

    domains = rng.choice(
        ["gmail.com", "outlook.com", "hotmail.co.uk", "yahoo.co.uk", "btinternet.com", "icloud.com"],
        size=n, p=[0.42, 0.18, 0.14, 0.10, 0.08, 0.08],
    )
    email = pd.Series([f"{f}.{l}{i % 997}@{d}".lower() for f, l, i, d in zip(first, last, idx, domains)])

    # Planted PII dirt: mixed case, padding, and missing values.
    mixed = rng.random(n) < 0.08
    email[mixed] = email[mixed].str.title()
    padded = rng.random(n) < 0.04
    email[padded] = "  " + email[padded] + " "
    missing = rng.random(n) < 0.017
    email[missing] = None

    dob_offset = rng.integers(0, 21900, size=n)          # ~1945 to ~2005
    dob = pd.to_datetime(np.datetime64("1945-01-01") + dob_offset.astype("timedelta64[D]"))

    created_offset = rng.integers(-1500, (HISTORY_END - HISTORY_START).days, size=n)
    created_at = pd.to_datetime(np.datetime64(HISTORY_START.isoformat()) + created_offset.astype("timedelta64[D]"))

    pc_area = rng.choice(POSTCODE_AREAS, size=n)
    pc_suffix = [f"{rng.integers(1, 9)}{chr(65 + rng.integers(0, 26))}{chr(65 + rng.integers(0, 26))}" for _ in range(n)]

    return pd.DataFrame({
        "customer_id": [f"CUS{i:07d}" for i in idx],
        "first_name": first,
        "last_name": last,
        "email": email,
        "phone": [f"07{rng.integers(100000000, 999999999)}" for _ in range(n)],
        "date_of_birth": dob.date if hasattr(dob, "date") else dob,
        "postcode": [f"{a} {s}" for a, s in zip(pc_area, pc_suffix)],
        "marketing_opt_in": rng.random(n) < 0.61,
        "membership_tier": rng.choice(MEMBERSHIP_TIERS, size=n, p=MEMBERSHIP_WEIGHTS),
        "created_at": created_at,
        "updated_at": created_at,
        "_loaded_at": load_ts,
    })


# --------------------------------------------------------------------------
# BOX OFFICE
# --------------------------------------------------------------------------
def build_transactions(rng, perf, price_bands, customers, agents, load_ts, sell_from, sell_to,
                       id_offset=0, fixed_loaded_at=None):
    """Generate orders, ticket lines and refunds for tickets sold in a window.

    id_offset
        Primary keys are generated by counting from 1. Without an offset, an
        incremental batch reuses the same ids as the initial load -- and since
        staging deduplicates on the natural key keeping the latest _loaded_at,
        the "new" rows silently REPLACE existing tickets instead of adding to
        them. The fact row count does not move and nothing errors. Every
        incremental batch therefore gets its own reserved id range.

    fixed_loaded_at
        In the initial load, _loaded_at is simulated as event time plus a
        realistic ingestion lag, which spreads ingestion timestamps across the
        whole history. That is right for backfilled history and wrong for a
        live batch: when a batch actually lands, EVERYTHING in it is ingested
        at the same moment, whatever the business date of the rows. Passing a
        fixed value models that -- and it is what makes the late-arrival case
        real, because a refund for a March ticket then carries today's
        ingestion timestamp while keeping its own event date.
    """
    live = perf[~perf["is_cancelled"]].reset_index(drop=True)

    # Expected occupancy blends production popularity, day of week and venue size.
    dow = live["performance_ts"].dt.dayofweek.values
    weekend_lift = np.where(np.isin(dow, [4, 5]), 0.14, 0.0)
    matinee_drag = np.where(live["performance_type"].values == "matinee", -0.08, 0.0)
    preview_drag = np.where(live["performance_type"].values == "preview", -0.18, 0.0)
    # Upper bound of 0.92, not 0.99. A theatre never sells the literal last
    # seat: there are always holds, kills for the sound desk, wheelchair
    # positions and unsold singles between parties. Leaving headroom also
    # means an incremental batch of late sales cannot push a performance
    # past its own capacity.
    occupancy = np.clip(
        0.34 + 0.50 * live["popularity"].values + weekend_lift + matinee_drag + preview_drag
        + rng.normal(0, 0.09, len(live)),
        0.08, 0.92,
    )
    seats_sold = (live["seats_available"].values * occupancy).astype(int)

    # Party size drives how tickets group into orders.
    #
    # This constant MUST match the true mean of the party-size distribution
    # sampled below. It was 2.35 against a distribution whose actual mean is
    # 2.60, which generated ~11% more tickets than seats_sold -- and on a
    # busy performance that meant selling more tickets than the house has
    # seats. Occupancy then came out above 100%, which is not a modelling
    # error but a physical impossibility in the source.
    #
    # Kept as a named constant next to the distribution so the two cannot
    # drift apart again unnoticed.
    PARTY_SIZES   = [1, 2, 2, 2, 3, 4, 4, 5, 6, 8]
    PARTY_WEIGHTS = [0.13, 0.20, 0.17, 0.15, 0.11, 0.10, 0.06, 0.04, 0.03, 0.01]
    avg_party = float(np.dot(PARTY_SIZES, PARTY_WEIGHTS))    # 2.60
    n_orders_per_perf = np.maximum((seats_sold / avg_party).astype(int), 1)

    perf_idx = np.repeat(np.arange(len(live)), n_orders_per_perf)
    n_orders = len(perf_idx)

    party = rng.choice(PARTY_SIZES, size=n_orders, p=PARTY_WEIGHTS)

    # ---- hard capacity cap ------------------------------------------------
    # Belt and braces on top of the corrected mean. Random party sizes can
    # still overshoot on an individual performance, so orders are accepted in
    # sequence until the house is full and the rest are dropped.
    #
    # The cap is applied at ORDER level, not ticket level: a party of four
    # either gets four seats or none. Truncating mid-order would leave the
    # order header claiming four tickets while only three exist, which is a
    # data defect I would then be inventing rather than modelling.
    seats_taken = (
        pd.DataFrame({"perf": perf_idx, "n": party})
        .groupby("perf")["n"].cumsum().to_numpy()
    )
    fits = seats_taken <= live["seats_available"].to_numpy()[perf_idx]
    perf_idx, party = perf_idx[fits], party[fits]
    n_orders = len(perf_idx)

    # Booking lead time: heavily front-loaded near the performance, long tail.
    lead_days = np.minimum(rng.exponential(38, n_orders), BOOKING_HORIZON_DAYS).astype(int)
    perf_day = live["day_offset"].values[perf_idx]
    order_day = perf_day - lead_days

    sell_from_off = (sell_from - HISTORY_START).days
    sell_to_off = (sell_to - HISTORY_START).days
    keep = (order_day >= sell_from_off) & (order_day <= sell_to_off)

    perf_idx, party, order_day = perf_idx[keep], party[keep], order_day[keep]
    n_orders = len(perf_idx)
    if n_orders == 0:
        empty = pd.DataFrame()
        return empty, empty, empty

    order_ts = _ts_series(order_day, rng)
    # Walk-up sales happen on the day, but never after the curtain goes up.
    curtain = (pd.to_datetime(pd.Series(live["performance_ts"].to_numpy()[perf_idx])).to_numpy()
               - np.timedelta64(20, "m"))
    order_ts = pd.Series(np.minimum(
        pd.to_datetime(pd.Series(order_ts)).to_numpy(), curtain))
    channel = rng.choice(CHANNELS, size=n_orders, p=CHANNEL_WEIGHTS)

    # Guest checkouts have no CRM record at all -> orphan customer_id.
    cust = rng.choice(customers["customer_id"].values, size=n_orders)
    guest = rng.random(n_orders) < GUEST_CHECKOUT_RATE
    cust = np.where(guest, np.array([f"CUS9{i:06d}" for i in range(n_orders)]), cust)

    agent_id = np.where(channel == "agent", rng.choice(agents["agent_id"].values, size=n_orders), None)

    promo_codes = np.array([p[0] for p in PROMOTIONS])
    has_promo = rng.random(n_orders) < 0.27
    promo = np.where(has_promo, rng.choice(promo_codes, size=n_orders), None)

    fee_per_ticket = np.array([BOOKING_FEE_BY_CHANNEL[c] for c in channel])

    orders = pd.DataFrame({
        "order_id": [f"ORD{id_offset + i:09d}" for i in range(1, n_orders + 1)],
        "customer_id": cust,
        "performance_id": live["performance_id"].values[perf_idx],
        "order_ts": order_ts,
        "channel": channel,
        "agent_id": agent_id,
        "payment_method": rng.choice(["card", "apple_pay", "paypal", "gift_voucher", "cash"],
                                     size=n_orders, p=[0.62, 0.16, 0.12, 0.06, 0.04]),
        "promo_code": promo,
        "ticket_count": party,
        "booking_fee_pence": fee_per_ticket * party,
        "order_status": np.where(rng.random(n_orders) < 0.006, "cancelled", "confirmed"),
        "currency_code": "GBP",
    })

    # ---- explode orders into ticket lines --------------------------------
    line_order_idx = np.repeat(np.arange(n_orders), party)
    n_lines = len(line_order_idx)

    venue_of_line = live["venue_id"].values[perf_idx][line_order_idx]
    base_price = live["base_price_pence"].values[perf_idx][line_order_idx]
    ptype = live["performance_type"].values[perf_idx][line_order_idx]

    # Pick a price band per line, weighted by how much of the house it is.
    band_lookup = {v: g for v, g in price_bands.groupby("venue_id")}
    band_ids = np.empty(n_lines, dtype=object)
    band_mult = np.empty(n_lines, dtype=float)
    for venue_id, grp in band_lookup.items():
        mask = venue_of_line == venue_id
        k = int(mask.sum())
        if k == 0:
            continue
        pick = rng.choice(len(grp), size=k, p=grp["seat_share"].values)
        band_ids[mask] = grp["price_band_id"].values[pick]
        band_mult[mask] = np.array([m for _, _, m in PRICE_BANDS])[grp["band_tier"].values[pick] - 1]

    type_mult = np.array([PERF_TYPE_MULT[t] for t in ptype])
    face_value = _round_to_50p(base_price * band_mult * type_mult * rng.uniform(0.95, 1.08, n_lines))

    # Comps and house seats are issued at zero. Real, and a trap for AVG().
    comps = rng.random(n_lines) < COMP_TICKET_RATE
    face_value[comps] = 0

    # Promotion discount, applied at line level from the order's promo code.
    promo_map = {p[0]: (p[2], p[3]) for p in PROMOTIONS}
    line_promo = orders["promo_code"].values[line_order_idx]
    discount = np.zeros(n_lines, dtype=np.int64)
    for code, (dtype_, dval) in promo_map.items():
        m = line_promo == code
        if not m.any():
            continue
        discount[m] = (face_value[m] * (dval / 100.0)).astype(np.int64) if dtype_ == "percent" else int(dval * 100)
    discount = np.minimum(discount, face_value)

    seat_row = rng.choice(list("ABCDEFGHJKLMNPQRS"), size=n_lines)
    seat_num = rng.integers(1, 45, size=n_lines)

    issued_ts = orders["order_ts"].values[line_order_idx]

    lines = pd.DataFrame({
        "ticket_id": [f"TKT{(id_offset * 10) + i:010d}" for i in range(1, n_lines + 1)],
        "order_id": orders["order_id"].values[line_order_idx],
        "performance_id": orders["performance_id"].values[line_order_idx],
        "price_band_id": band_ids,
        "seat_row": seat_row,
        "seat_number": seat_num,
        "face_value_pence": face_value,
        "discount_pence": discount,
        "ticket_status": "issued",
        "issued_ts": issued_ts,
    })

    # ---- refunds ---------------------------------------------------------
    refund_mask = rng.random(n_lines) < REFUND_RATE
    ref_idx = np.flatnonzero(refund_mask)
    refund_lag = rng.integers(1, 45, size=len(ref_idx))
    refund_amount = (lines["face_value_pence"].values[ref_idx] - lines["discount_pence"].values[ref_idx])
    # Planted defect: a small number of refunds exceed what was actually paid.
    over = rng.random(len(ref_idx)) < 0.008
    refund_amount = np.where(over, (refund_amount * 1.35).astype(np.int64), refund_amount)

    refunds = pd.DataFrame({
        "refund_id": [f"REF{id_offset + i:09d}" for i in range(1, len(ref_idx) + 1)],
        "ticket_id": lines["ticket_id"].values[ref_idx],
        "order_id": lines["order_id"].values[ref_idx],
        "refund_ts": pd.to_datetime(lines["issued_ts"].values[ref_idx]) + pd.to_timedelta(refund_lag, unit="D"),
        "refund_amount_pence": refund_amount,
        "refund_reason": rng.choice(
            ["customer_request", "performance_cancelled", "duplicate_booking", "goodwill", "card_dispute"],
            size=len(ref_idx), p=[0.55, 0.18, 0.12, 0.10, 0.05]),
    })
    lines.loc[ref_idx, "ticket_status"] = "refunded"

    # ---- ingestion metadata, incl. late arrivals -------------------------
    for df, ts_col in ((orders, "order_ts"), (lines, "issued_ts"), (refunds, "refund_ts")):
        n = len(df)
        if fixed_loaded_at is not None:
            # A real batch lands all at once. Every row carries the same
            # ingestion timestamp regardless of its business date.
            df["_loaded_at"] = fixed_loaded_at
        else:
            lag_hours = rng.integers(1, 7, size=n).astype(float)
            late = rng.random(n) < LATE_ARRIVAL_RATE
            lag_hours[late] = rng.integers(26, 74, size=int(late.sum()))
            df["_loaded_at"] = pd.to_datetime(df[ts_col]) + pd.to_timedelta(lag_hours, unit="h")
        df["_batch_id"] = load_ts.strftime("%Y%m%d%H%M%S")

    # ---- duplicate delivery ---------------------------------------------
    dup_idx = rng.choice(len(lines), size=int(len(lines) * DUPLICATE_RATE), replace=False)
    dups = lines.iloc[dup_idx].copy()
    dups["_loaded_at"] = dups["_loaded_at"] + pd.to_timedelta(rng.integers(1, 30, len(dups)), unit="h")
    dups["_batch_id"] = dups["_batch_id"] + "_R"
    lines = pd.concat([lines, dups], ignore_index=True)

    return orders, lines, refunds


# --------------------------------------------------------------------------
def main():
    global N_VENUES
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["initial", "incremental"], default="initial")
    ap.add_argument("--batch-date", default=None, help="YYYY-MM-DD, incremental mode only")
    ap.add_argument("--out", default="data/raw")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--venues", type=int, default=N_VENUES, help="size of the modelled estate")
    args = ap.parse_args()

    N_VENUES = args.venues
    rng = np.random.default_rng(args.seed if args.mode == "initial" else args.seed + 1)
    os.makedirs(args.out, exist_ok=True)

    if args.mode == "initial":
        load_ts = datetime.combine(HISTORY_END + timedelta(days=1), datetime.min.time())
        venues, price_bands, productions, agents = build_catalogue(rng, load_ts)
        perf = build_performances(rng, venues, productions, load_ts)
        customers = build_customers(rng, N_CUSTOMERS, load_ts)
        promos = pd.DataFrame(PROMOTIONS, columns=[
            "promo_code", "promo_name", "discount_type", "discount_value", "valid_from", "valid_to"])
        promos["_loaded_at"] = load_ts

        orders, lines, refunds = build_transactions(
            rng, perf, price_bands, customers, agents, load_ts, HISTORY_START, HISTORY_END)

        out = {
            "cat_venues": venues.drop(columns=["base_price_pence"]),
            "cat_price_bands": price_bands.drop(columns=["seat_share"]),
            "cat_productions": productions.drop(columns=["popularity"]),
            "cat_performances": perf[["performance_id", "production_id", "venue_id", "performance_ts",
                                      "performance_type", "seats_available", "is_cancelled", "_loaded_at"]],
            "cat_sales_agents": agents,
            "crm_customers": customers,
            "crm_promotions": promos,
            "bo_orders": orders,
            "bo_order_lines": lines,
            "bo_refunds": refunds,
        }
        perf.to_pickle(os.path.join(args.out, "_perf_state.pkl"))
        price_bands.to_pickle(os.path.join(args.out, "_band_state.pkl"))
        customers.to_pickle(os.path.join(args.out, "_cust_state.pkl"))
        agents.to_pickle(os.path.join(args.out, "_agent_state.pkl"))

    else:
        batch_date = date.fromisoformat(args.batch_date) if args.batch_date else INCREMENTAL_BATCH_DATE
        load_ts = datetime.combine(batch_date, datetime.min.time()) + timedelta(hours=6)

        # Reserve an id range for this batch so its keys cannot collide with
        # the initial load or with any other batch. 100k orders of headroom
        # per batch is comfortably more than a day of sales.
        batch_offset = 900_000_000 + (batch_date - HISTORY_START).days * 100_000
        perf = pd.read_pickle(os.path.join(args.out, "_perf_state.pkl"))
        price_bands = pd.read_pickle(os.path.join(args.out, "_band_state.pkl"))
        customers = pd.read_pickle(os.path.join(args.out, "_cust_state.pkl"))
        agents = pd.read_pickle(os.path.join(args.out, "_agent_state.pkl"))

        # New sales for this batch date, plus a late-arriving tail from prior days.
        orders, lines, refunds = build_transactions(
            rng, perf, price_bands, customers, agents, load_ts,
            batch_date - timedelta(days=2), batch_date,
            id_offset=batch_offset,
            fixed_loaded_at=pd.Timestamp(load_ts))

        # CRM changes: tier upgrades and email corrections, for the SCD2 demo.
        changed = customers.sample(400, random_state=args.seed).copy()
        upgrade = np.array(MEMBERSHIP_TIERS)
        changed["membership_tier"] = rng.choice(upgrade, size=len(changed), p=[0.05, 0.30, 0.40, 0.25])
        fix = rng.random(len(changed)) < 0.25
        changed.loc[fix, "email"] = changed.loc[fix, "email"].astype(str).str.replace(
            "@", ".new@", regex=False)
        changed["updated_at"] = load_ts
        changed["_loaded_at"] = load_ts

        out = {
            "bo_orders": orders,
            "bo_order_lines": lines,
            "bo_refunds": refunds,
            "crm_customers": changed,
        }
        suffix = f"_delta_{batch_date.isoformat()}"
        out = {f"{k}{suffix}": v for k, v in out.items()}

    for name, df in out.items():
        path = os.path.join(args.out, f"{name}.csv.gz")
        df.to_csv(path, index=False, compression="gzip")
        print(f"  {name:36s} {len(df):>10,} rows  ->  {path}")

    print(f"\nDone. mode={args.mode}")


if __name__ == "__main__":
    main()
