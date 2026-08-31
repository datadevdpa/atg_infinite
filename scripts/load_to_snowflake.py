#!/usr/bin/env python3
"""
EL: land the generated extracts into Snowflake RAW.
=====================================================================

This is the "E" and the "L" of the ELT. It does exactly three things and
deliberately no transformation at all:

    1. PUT the gzipped CSVs onto an internal stage
    2. COPY INTO the RAW tables
    3. report row counts so the load can be verified rather than assumed

Design notes worth defending
----------------------------
* PUT/COPY rather than INSERT. Row-by-row inserts of 4 million tickets would
  take hours and burn credits; COPY is Snowflake's bulk path and runs in
  parallel across the files on the stage.

* PURGE = FALSE. Files stay on the stage after loading. Storage is pennies and
  being able to re-run a load without regenerating the source is worth far
  more than the saving.

* ON_ERROR = ABORT_STATEMENT for the initial load: if the landing zone is
  wrong, everything downstream is wrong, and a partial load is harder to
  diagnose than a failed one.

* Incremental batches APPEND. RAW is append-only -- history of what arrived is
  never modified. The one exception is crm_customers, which is a current-state
  extract and is MERGEd, because the SCD2 snapshot needs to see the source
  change in order to record it.

Credentials come from environment variables. Nothing is read from a file in
the repository and nothing is ever printed.

Usage:
    python scripts/load_to_snowflake.py --mode initial
    python scripts/load_to_snowflake.py --mode incremental --batch-date 2025-09-01
"""
from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path

import snowflake.connector

TABLES_INITIAL = [
    "cat_venues", "cat_productions", "cat_performances",
    "cat_price_bands", "cat_sales_agents",
    "crm_customers", "crm_promotions",
    "bo_orders", "bo_order_lines", "bo_refunds",
]

# Column order must match the CSV header order the generator writes.
COLUMN_ORDER = {
    "bo_orders": "order_id,customer_id,performance_id,order_ts,channel,agent_id,"
                 "payment_method,promo_code,ticket_count,booking_fee_pence,"
                 "order_status,currency_code,_loaded_at,_batch_id",
    "bo_order_lines": "ticket_id,order_id,performance_id,price_band_id,seat_row,"
                      "seat_number,face_value_pence,discount_pence,ticket_status,"
                      "issued_ts,_loaded_at,_batch_id",
    "bo_refunds": "refund_id,ticket_id,order_id,refund_ts,refund_amount_pence,"
                  "refund_reason,_loaded_at,_batch_id",
    "cat_venues": "venue_id,venue_name,city,region,seating_capacity,ownership_type,"
                  "opened_year,_loaded_at",
    "cat_productions": "production_id,production_title,genre,producer,is_touring,_loaded_at",
    "cat_performances": "performance_id,production_id,venue_id,performance_ts,"
                        "performance_type,seats_available,is_cancelled,_loaded_at",
    "cat_price_bands": "price_band_id,venue_id,band_name,band_tier,standard_price_pence,_loaded_at",
    "cat_sales_agents": "agent_id,agent_name,commission_rate,_loaded_at",
    "crm_customers": "customer_id,first_name,last_name,email,phone,date_of_birth,"
                     "postcode,marketing_opt_in,membership_tier,created_at,updated_at,_loaded_at",
    "crm_promotions": "promo_code,promo_name,discount_type,discount_value,"
                      "valid_from,valid_to,_loaded_at",
}


def connect(database: str):
    """Connect using key-pair auth if a key is configured, otherwise password."""
    account = os.environ["SNOWFLAKE_ACCOUNT"]
    user = os.environ["SNOWFLAKE_USER"]
    role = os.environ.get("SNOWFLAKE_ROLE", "ACCOUNTADMIN")
    warehouse = os.environ.get("SNOWFLAKE_WAREHOUSE", "ATG_TRANSFORM_WH")

    key_path = os.environ.get("SNOWFLAKE_PRIVATE_KEY_PATH")
    common = dict(
        account=account, user=user, role=role, warehouse=warehouse,
        database=database, schema="RAW",
        session_parameters={"QUERY_TAG": "atg-el-load"},
    )

    if key_path:
        from cryptography.hazmat.backends import default_backend
        from cryptography.hazmat.primitives import serialization

        passphrase = os.environ.get("SNOWFLAKE_PRIVATE_KEY_PASSPHRASE") or None
        with open(os.path.expanduser(key_path), "rb") as fh:
            pkey = serialization.load_pem_private_key(
                fh.read(),
                password=passphrase.encode() if passphrase else None,
                backend=default_backend(),
            )
        common["private_key"] = pkey.private_bytes(
            encoding=serialization.Encoding.DER,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        )
    else:
        common["password"] = os.environ["SNOWFLAKE_PASSWORD"]

    return snowflake.connector.connect(**common)


def put_and_copy(cur, table: str, path: Path, truncate: bool) -> int:
    stage_path = f"@atg_landing_stage/{table}/"

    if truncate:
        cur.execute(f"truncate table if exists {table}")

    t0 = time.time()
    # AUTO_COMPRESS off: the generator already wrote gzip. Compressing an
    # already-compressed file wastes time and gains nothing.
    cur.execute(
        f"put file://{path.resolve()} {stage_path} "
        f"auto_compress=false overwrite=true parallel=8"
    )
    print(f"    staged in {time.time() - t0:5.1f}s", flush=True)

    t0 = time.time()
    cur.execute(
        f"copy into {table} ({COLUMN_ORDER[table]}) "
        f"from {stage_path}{path.name} "
        f"file_format = (format_name = ff_csv_gz) "
        f"on_error = abort_statement purge = false"
    )
    loaded = sum(row[2] for row in cur.fetchall() if isinstance(row[2], int)) \
        if cur.rowcount else 0
    print(f"    copied in {time.time() - t0:5.1f}s", flush=True)

    cur.execute(f"select count(*) from {table}")
    return cur.fetchone()[0]


def merge_customers(cur, path: Path):
    """
    CRM is a current-state extract, so an incremental batch UPDATES existing
    customers rather than appending. This is what makes the SCD2 snapshot do
    real work: the source row changes, the snapshot notices, and a new version
    is written with the old one closed off.
    """
    cur.execute("create or replace temporary table crm_customers_delta like crm_customers")
    cur.execute(
        f"put file://{path.resolve()} @atg_landing_stage/crm_delta/ "
        f"auto_compress=false overwrite=true"
    )
    cur.execute(
        f"copy into crm_customers_delta ({COLUMN_ORDER['crm_customers']}) "
        f"from @atg_landing_stage/crm_delta/{path.name} "
        f"file_format = (format_name = ff_csv_gz) on_error = abort_statement"
    )
    cur.execute("""
        merge into crm_customers as target
        using crm_customers_delta as src
            on target.customer_id = src.customer_id
        when matched then update set
            target.first_name       = src.first_name,
            target.last_name        = src.last_name,
            target.email            = src.email,
            target.phone            = src.phone,
            target.date_of_birth    = src.date_of_birth,
            target.postcode         = src.postcode,
            target.marketing_opt_in = src.marketing_opt_in,
            target.membership_tier  = src.membership_tier,
            target.updated_at       = src.updated_at,
            target._loaded_at       = src._loaded_at
        when not matched then insert
            (customer_id, first_name, last_name, email, phone, date_of_birth,
             postcode, marketing_opt_in, membership_tier, created_at, updated_at, _loaded_at)
        values
            (src.customer_id, src.first_name, src.last_name, src.email, src.phone,
             src.date_of_birth, src.postcode, src.marketing_opt_in,
             src.membership_tier, src.created_at, src.updated_at, src._loaded_at)
    """)
    updated, inserted = cur.fetchone()[:2]
    print(f"    crm_customers merged: {updated:,} updated, {inserted:,} inserted")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["initial", "incremental"], default="initial")
    ap.add_argument("--batch-date", default=None)
    ap.add_argument("--data-dir", default="data/raw")
    ap.add_argument("--database", default=os.environ.get("SNOWFLAKE_DATABASE", "ATG_PROD"))
    args = ap.parse_args()

    data_dir = Path(args.data_dir)
    if not data_dir.exists():
        sys.exit(f"No such directory: {data_dir}. Run generate_source_data.py first.")

    conn = connect(args.database)
    cur = conn.cursor()
    cur.execute(f"use schema {args.database}.raw")

    print(f"\nLoading into {args.database}.RAW  (mode={args.mode})\n" + "=" * 62)

    if args.mode == "initial":
        for table in TABLES_INITIAL:
            path = data_dir / f"{table}.csv.gz"
            if not path.exists():
                print(f"  {table:22s} SKIPPED (no file)")
                continue
            print(f"  {table:22s} {path.stat().st_size / 1e6:8.1f} MB")
            total = put_and_copy(cur, table, path, truncate=True)
            print(f"    -> {total:,} rows in {table}\n")
    else:
        if not args.batch_date:
            sys.exit("--batch-date is required in incremental mode")
        suffix = f"_delta_{args.batch_date}"
        for table in ["bo_orders", "bo_order_lines", "bo_refunds"]:
            path = data_dir / f"{table}{suffix}.csv.gz"
            if not path.exists():
                print(f"  {table:22s} SKIPPED (no file)")
                continue
            print(f"  {table:22s} appending batch {args.batch_date}")
            total = put_and_copy(cur, table, path, truncate=False)
            print(f"    -> {total:,} rows in {table}\n")

        cust = data_dir / f"crm_customers{suffix}.csv.gz"
        if cust.exists():
            print("  crm_customers          merging change batch")
            merge_customers(cur, cust)

    cur.close()
    conn.close()
    print("=" * 62 + "\nLoad complete.\n")


if __name__ == "__main__":
    main()
