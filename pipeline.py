"""
EpiTrack — Data Ingestion Pipeline
====================================
Sources:
  1. WHO Global Health Observatory (GHO) OData API — no key required
     Base: https://ghoapi.azureedge.net/api
  2. WHO Disease Outbreak News API — no key required
     Base: https://www.who.int/api/news/diseaseoutbreaknews
  3. CDC Open Data (Socrata SODA API) — no key required
     Base: https://data.cdc.gov/resource

Run:
    pip install requests pandas psycopg2-binary sqlalchemy tqdm python-dotenv
    python ingestion/pipeline.py
"""

import os
import time
import logging
import requests
import pandas as pd
from datetime import datetime, date
from typing import Optional
from sqlalchemy import create_engine, text
from tqdm import tqdm
from dotenv import load_dotenv

load_dotenv()
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s — %(message)s",
    handlers=[
        logging.FileHandler("epitrack_ingestion.log"),
        logging.StreamHandler()
    ]
)
log = logging.getLogger("EpiTrack")

# ──────────────────────────────────────────────────────────────
# Database connection
# ──────────────────────────────────────────────────────────────
DB_URL = os.getenv(
    "DATABASE_URL",
    "postgresql://epitrack_user:epitrack_pass@localhost:5432/epitrack"
)
engine = create_engine(DB_URL, pool_pre_ping=True)

# ──────────────────────────────────────────────────────────────
# API constants
# ──────────────────────────────────────────────────────────────
WHO_GHO_BASE    = "https://ghoapi.azureedge.net/api"
WHO_DON_BASE    = "https://www.who.int/api/news/diseaseoutbreaknews"
CDC_SODA_BASE   = "https://data.cdc.gov/resource"
REQUEST_DELAY   = 0.5   # seconds between requests (be a good API citizen)
PAGE_SIZE       = 5000  # Socrata default max

# WHO GHO disease indicator codes we care about
WHO_INDICATORS = {
    "MDG_0000000017": "Tuberculosis",
    "MALARIA_EST_INCIDENCE": "Malaria",
    "HIV_0000000001": "HIV/AIDS",
    "WHS3_51": "Cholera",
    "WHS3_52": "Typhoid",
    "WHS3_43": "Measles",
    "WHS3_48": "Pertussis",
    "WHS3_53": "Meningitis",
    "WHS3_41": "Diphtheria",
    "WHS3_49": "Poliomyelitis",
}

# CDC NNDSS Socrata dataset IDs (data.cdc.gov)
CDC_NNDSS_DATASETS = {
    "9dja-xn8c": "NNDSS Weekly - Infectious Diseases",
    "fhky-rtsk": "NNDSS Annual Summary",
    "swc5-untb": "PLACES County Health Data 2024",
}

# ──────────────────────────────────────────────────────────────
# Helper utilities
# ──────────────────────────────────────────────────────────────

def get_json(url: str, params: dict = None, retries: int = 3) -> dict | list | None:
    """HTTP GET with retry logic and rate limiting."""
    for attempt in range(retries):
        try:
            resp = requests.get(url, params=params, timeout=30)
            resp.raise_for_status()
            time.sleep(REQUEST_DELAY)
            return resp.json()
        except requests.exceptions.HTTPError as e:
            log.warning(f"HTTP {e.response.status_code} on attempt {attempt+1}: {url}")
            if e.response.status_code == 429:
                time.sleep(10 * (attempt + 1))  # Back off on rate limit
        except Exception as e:
            log.warning(f"Request error attempt {attempt+1}: {e}")
            time.sleep(2 ** attempt)
    log.error(f"All retries failed for: {url}")
    return None


def log_ingestion(source: str, url: str, fetched: int, inserted: int,
                  updated: int = 0, failed: int = 0,
                  status: str = "success", error: str = None):
    with engine.begin() as conn:
        conn.execute(text("""
            INSERT INTO ingestion_log
                (source_name, endpoint_url, records_fetched, records_inserted,
                 records_updated, records_failed, status, error_message, started_at)
            VALUES (:source, :url, :fetched, :inserted, :updated,
                    :failed, :status, :error, NOW())
        """), {
            "source": source, "url": url, "fetched": fetched,
            "inserted": inserted, "updated": updated, "failed": failed,
            "status": status, "error": error
        })


# ──────────────────────────────────────────────────────────────
# SOURCE 1: WHO Global Health Observatory OData API
# ──────────────────────────────────────────────────────────────

def fetch_who_indicators():
    """
    Fetch the full list of available GHO indicators.
    Useful for discovering new disease codes.
    """
    log.info("Fetching WHO GHO indicator list...")
    url = f"{WHO_GHO_BASE}/Indicator"
    data = get_json(url, {"$format": "json"})
    if not data:
        return pd.DataFrame()
    df = pd.DataFrame(data.get("value", []))
    log.info(f"Found {len(df)} WHO GHO indicators")
    return df[["IndicatorCode", "IndicatorName"]] if not df.empty else df


def fetch_who_gho_indicator(indicator_code: str) -> pd.DataFrame:
    """
    Fetch all data for a single WHO GHO indicator.
    Returns rows with: country_code, year, numeric_value, low, high.
    """
    url = f"{WHO_GHO_BASE}/{indicator_code}"
    all_records = []
    skip = 0
    batch = 1000

    while True:
        params = {
            "$format": "json",
            "$skip":   skip,
            "$top":    batch,
            "$filter": "SpatialDimType eq 'COUNTRY'"  # country-level only
        }
        data = get_json(url, params)
        if not data:
            break

        records = data.get("value", [])
        if not records:
            break

        all_records.extend(records)
        skip += batch

        if len(records) < batch:
            break  # Last page

    if not all_records:
        return pd.DataFrame()

    df = pd.DataFrame(all_records)
    # Normalize key fields
    df = df.rename(columns={
        "SpatialDim":   "country_code",
        "TimeDim":      "year",
        "NumericValue": "value",
        "High":         "high",
        "Low":          "low",
    })
    df["who_indicator_code"] = indicator_code
    df["data_source"] = "WHO GHO API"

    keep = ["country_code", "year", "value", "high", "low", "who_indicator_code", "data_source"]
    return df[[c for c in keep if c in df.columns]].dropna(subset=["country_code", "year", "value"])


def ingest_who_gho():
    """Main function: pull all tracked WHO indicators and upsert to DB."""
    log.info("═══ Starting WHO GHO ingestion ═══")
    total_inserted = 0

    for indicator_code, disease_name in tqdm(WHO_INDICATORS.items(), desc="WHO indicators"):
        log.info(f"  Fetching {indicator_code} ({disease_name})...")
        df = fetch_who_gho_indicator(indicator_code)

        if df.empty:
            log.warning(f"  No data returned for {indicator_code}")
            continue

        log.info(f"  {len(df)} records retrieved")

        with engine.begin() as conn:
            # Resolve disease_id from who_indicator_code
            result = conn.execute(text(
                "SELECT disease_id FROM diseases WHERE who_indicator_code = :code"
            ), {"code": indicator_code}).fetchone()

            if not result:
                log.warning(f"  Disease not found in DB for code {indicator_code} — skipping")
                continue

            disease_id = result[0]

            inserted = 0
            for _, row in df.iterrows():
                try:
                    conn.execute(text("""
                        INSERT INTO global_disease_burden
                            (disease_id, country_code, year, incidence_per_100k,
                             who_indicator_code, data_source)
                        VALUES
                            (:disease_id, :country_code, :year, :value,
                             :who_code, 'WHO GHO API')
                        ON CONFLICT (disease_id, country_code, year, who_indicator_code)
                        DO UPDATE SET
                            incidence_per_100k = EXCLUDED.incidence_per_100k,
                            ingested_at        = NOW()
                    """), {
                        "disease_id":   disease_id,
                        "country_code": row["country_code"],
                        "year":         int(row["year"]),
                        "value":        float(row["value"]),
                        "who_code":     indicator_code,
                    })
                    inserted += 1
                except Exception as e:
                    log.debug(f"  Row error: {e}")

            total_inserted += inserted
            log.info(f"  Upserted {inserted} rows for {disease_name}")

        log_ingestion(
            "WHO GHO API", f"{WHO_GHO_BASE}/{indicator_code}",
            len(df), inserted
        )

    log.info(f"═══ WHO GHO complete — {total_inserted} total rows ═══")


# ──────────────────────────────────────────────────────────────
# SOURCE 2: WHO Disease Outbreak News (DON) API
# ──────────────────────────────────────────────────────────────

def fetch_who_don_alerts(limit: int = 500) -> pd.DataFrame:
    """
    Fetch WHO Disease Outbreak News entries.
    Returns alert records with disease, country, date, severity.
    """
    log.info("Fetching WHO Disease Outbreak News...")
    url = f"{WHO_DON_BASE}"
    params = {
        "$top":     limit,
        "$orderby": "PublicationDate desc",
        "$format":  "json",
    }
    data = get_json(url, params)
    if not data:
        return pd.DataFrame()

    records = data.get("value", data if isinstance(data, list) else [])
    df = pd.DataFrame(records)

    if df.empty:
        return df

    log.info(f"WHO DON: {len(df)} alerts fetched")
    return df


def ingest_who_don():
    """Ingest WHO DON alerts into outbreak_alerts table."""
    log.info("═══ Starting WHO DON ingestion ═══")
    df = fetch_who_don_alerts(limit=1000)

    if df.empty:
        log.warning("No WHO DON alerts returned")
        return

    inserted = 0
    with engine.begin() as conn:
        for _, row in tqdm(df.iterrows(), total=len(df), desc="WHO DON alerts"):
            try:
                # Map country name to code via DB lookup
                country_raw = str(row.get("CountryName", row.get("country", "")))
                country_result = conn.execute(text("""
                    SELECT country_code FROM countries
                    WHERE LOWER(country_name) = LOWER(:name)
                       OR LOWER(country_name) LIKE LOWER(:partial)
                    LIMIT 1
                """), {"name": country_raw, "partial": f"%{country_raw}%"}).fetchone()

                country_code = country_result[0] if country_result else None

                # Try to extract alert date
                alert_date_raw = row.get("PublicationDate", row.get("AlertDate", None))
                if alert_date_raw:
                    alert_date = pd.to_datetime(alert_date_raw, errors="coerce").date()
                else:
                    alert_date = date.today()

                conn.execute(text("""
                    INSERT INTO outbreak_alerts
                        (who_alert_id, disease_name_raw, country_code, country_name_raw,
                         alert_date, title, summary, severity, alert_status, source_url)
                    VALUES
                        (:alert_id, :disease, :country_code, :country_raw,
                         :alert_date, :title, :summary,
                         COALESCE(:severity, 'Unknown'),
                         COALESCE(:status, 'Unknown'),
                         :url)
                    ON CONFLICT (who_alert_id) DO UPDATE SET
                        severity     = EXCLUDED.severity,
                        alert_status = EXCLUDED.alert_status,
                        ingested_at  = NOW()
                """), {
                    "alert_id":    str(row.get("Id", row.get("id", ""))),
                    "disease":     str(row.get("DiseaseName", row.get("disease", "Unknown")))[:200],
                    "country_code": country_code,
                    "country_raw": country_raw[:150],
                    "alert_date":  alert_date,
                    "title":       str(row.get("Title", ""))[:500],
                    "summary":     str(row.get("Summary", row.get("description", "")))[:2000],
                    "severity":    str(row.get("Severity", "Unknown"))[:20],
                    "status":      str(row.get("Status", "Unknown"))[:30],
                    "url":         str(row.get("Url", row.get("url", ""))),
                })
                inserted += 1
            except Exception as e:
                log.debug(f"WHO DON row error: {e}")

    log.info(f"═══ WHO DON complete — {inserted} alerts inserted/updated ═══")
    log_ingestion("WHO DON API", WHO_DON_BASE, len(df), inserted)


# ──────────────────────────────────────────────────────────────
# SOURCE 3: CDC Socrata SODA API (data.cdc.gov)
# ──────────────────────────────────────────────────────────────

def fetch_cdc_soda(dataset_id: str, where_clause: str = None,
                   order: str = None, limit: int = 50000) -> pd.DataFrame:
    """
    Fetch records from any CDC Socrata dataset.
    No API key required for public datasets.
    """
    url = f"{CDC_SODA_BASE}/{dataset_id}.json"
    all_rows = []
    offset = 0

    while True:
        params = {
            "$limit":  min(PAGE_SIZE, limit - offset),
            "$offset": offset,
        }
        if where_clause:
            params["$where"] = where_clause
        if order:
            params["$order"] = order

        data = get_json(url, params)
        if not data or not isinstance(data, list) or len(data) == 0:
            break

        all_rows.extend(data)
        offset += len(data)

        if offset >= limit or len(data) < PAGE_SIZE:
            break

    log.info(f"CDC SODA [{dataset_id}]: {len(all_rows)} rows fetched")
    return pd.DataFrame(all_rows)


def ingest_cdc_nndss_weekly():
    """
    Ingest CDC NNDSS weekly infectious disease surveillance data.
    Dataset: NNDSS Weekly Tables on data.cdc.gov
    """
    log.info("═══ Starting CDC NNDSS Weekly ingestion ═══")

    # Fetch 2 most recent MMWR years
    current_year = datetime.now().year
    dataset_id = "9dja-xn8c"  # NNDSS Weekly

    df = fetch_cdc_soda(
        dataset_id,
        where_clause=f"mmwr_year >= {current_year - 2}",
        order="mmwr_year DESC, mmwr_week DESC",
        limit=100000
    )

    if df.empty:
        log.warning("No CDC NNDSS data returned")
        return

    log.info(f"Processing {len(df)} NNDSS rows...")
    inserted = 0

    with engine.begin() as conn:
        for _, row in tqdm(df.iterrows(), total=len(df), desc="CDC NNDSS"):
            try:
                disease_name = str(row.get("disease", row.get("condition", ""))).strip()
                if not disease_name:
                    continue

                # Fuzzy-match disease name in DB
                disease_result = conn.execute(text("""
                    SELECT disease_id FROM diseases
                    WHERE LOWER(disease_name) = LOWER(:name)
                       OR LOWER(disease_name) LIKE LOWER(:partial)
                    LIMIT 1
                """), {"name": disease_name, "partial": f"%{disease_name.split()[0]}%"}).fetchone()

                if not disease_result:
                    continue

                disease_id = disease_result[0]

                state_abbr = str(row.get("reporting_area", "")).strip()
                if not state_abbr or len(state_abbr) != 2:
                    continue

                state_result = conn.execute(text(
                    "SELECT state_fips FROM us_states WHERE state_abbr = :abbr"
                ), {"abbr": state_abbr.upper()}).fetchone()

                state_fips = state_result[0] if state_result else None

                mmwr_year = int(row.get("mmwr_year", 0))
                mmwr_week = int(row.get("mmwr_week", 0))
                if mmwr_year == 0 or mmwr_week == 0:
                    continue

                current_cases = row.get("current_week", row.get("cases", None))
                cumulative = row.get("cumulative_ytd", row.get("cum_2024", None))

                conn.execute(text("""
                    INSERT INTO us_disease_surveillance
                        (disease_id, state_fips, mmwr_year, mmwr_week,
                         current_week_cases, cumulative_ytd, data_source)
                    VALUES
                        (:disease_id, :state_fips, :mmwr_year, :mmwr_week,
                         :cases, :cumulative, 'CDC NNDSS SODA API')
                    ON CONFLICT (disease_id, state_fips, mmwr_year, mmwr_week)
                    DO UPDATE SET
                        current_week_cases = EXCLUDED.current_week_cases,
                        cumulative_ytd     = EXCLUDED.cumulative_ytd,
                        ingested_at        = NOW()
                """), {
                    "disease_id": disease_id,
                    "state_fips": state_fips,
                    "mmwr_year":  mmwr_year,
                    "mmwr_week":  mmwr_week,
                    "cases":      int(current_cases) if current_cases else None,
                    "cumulative": int(cumulative) if cumulative else None,
                })
                inserted += 1

            except Exception as e:
                log.debug(f"NNDSS row error: {e}")

    log.info(f"═══ CDC NNDSS complete — {inserted} rows ═══")
    log_ingestion("CDC NNDSS SODA API",
                  f"{CDC_SODA_BASE}/{dataset_id}.json",
                  len(df), inserted)


def ingest_cdc_vaccination():
    """
    Ingest CDC childhood vaccination coverage by state.
    Dataset: Child Vaccination Coverage
    """
    log.info("═══ Starting CDC Vaccination Coverage ingestion ═══")
    # CDC NIS vaccination coverage dataset
    dataset_id = "vh55-3he6"
    df = fetch_cdc_soda(dataset_id, limit=50000)

    if df.empty:
        log.warning("No vaccination data returned")
        return

    inserted = 0
    with engine.begin() as conn:
        for _, row in tqdm(df.iterrows(), total=len(df), desc="CDC Vaccination"):
            try:
                coverage_str = str(row.get("estimate", row.get("coverage", "0"))).replace("%", "")
                coverage = float(coverage_str) if coverage_str.replace(".", "").isdigit() else None

                state_abbr = str(row.get("geography", "")).strip()
                state_result = conn.execute(text(
                    "SELECT state_fips FROM us_states WHERE state_abbr = :abbr"
                ), {"abbr": state_abbr.upper()}).fetchone()

                conn.execute(text("""
                    INSERT INTO us_vaccination_coverage
                        (vaccine_type, state_fips, survey_year, age_group, coverage_pct, data_source)
                    VALUES (:vax, :state, :year, :age, :coverage, 'CDC NIS SODA API')
                    ON CONFLICT DO NOTHING
                """), {
                    "vax":      str(row.get("vaccine", "Unknown"))[:100],
                    "state":    state_result[0] if state_result else None,
                    "year":     int(row.get("year_season", datetime.now().year)),
                    "age":      str(row.get("dimension", "All ages"))[:50],
                    "coverage": coverage,
                })
                inserted += 1
            except Exception as e:
                log.debug(f"Vaccination row error: {e}")

    log.info(f"═══ CDC Vaccination complete — {inserted} rows ═══")


# ──────────────────────────────────────────────────────────────
# MAIN ORCHESTRATOR
# ──────────────────────────────────────────────────────────────

def run_full_pipeline():
    log.info("╔══════════════════════════════════════════╗")
    log.info("║  EpiTrack Full Ingestion Pipeline        ║")
    log.info(f"║  Started: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}              ║")
    log.info("╚══════════════════════════════════════════╝")

    start = datetime.now()

    # 1. Global WHO GHO data
    try:
        ingest_who_gho()
    except Exception as e:
        log.error(f"WHO GHO pipeline failed: {e}")

    # 2. WHO Outbreak Alerts
    try:
        ingest_who_don()
    except Exception as e:
        log.error(f"WHO DON pipeline failed: {e}")

    # 3. US CDC NNDSS Weekly
    try:
        ingest_cdc_nndss_weekly()
    except Exception as e:
        log.error(f"CDC NNDSS pipeline failed: {e}")

    # 4. CDC Vaccination Coverage
    try:
        ingest_cdc_vaccination()
    except Exception as e:
        log.error(f"CDC Vaccination pipeline failed: {e}")

    # 5. Refresh materialized views
    log.info("Refreshing materialized views...")
    try:
        with engine.begin() as conn:
            conn.execute(text("CALL refresh_all_views()"))
        log.info("Materialized views refreshed")
    except Exception as e:
        log.error(f"View refresh failed: {e}")

    elapsed = (datetime.now() - start).seconds
    log.info(f"╔══════════════════════════════════╗")
    log.info(f"║  Pipeline complete in {elapsed}s       ║")
    log.info(f"╚══════════════════════════════════╝")


if __name__ == "__main__":
    import sys
    if len(sys.argv) > 1:
        # Allow running individual sources: python pipeline.py who_gho
        source = sys.argv[1]
        {"who_gho": ingest_who_gho,
         "who_don": ingest_who_don,
         "cdc_nndss": ingest_cdc_nndss_weekly,
         "cdc_vax": ingest_cdc_vaccination,
         }.get(source, run_full_pipeline)()
    else:
        run_full_pipeline()
