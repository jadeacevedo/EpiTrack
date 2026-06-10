-- =============================================================
-- EpiTrack: Global Disease Surveillance System
-- Schema: 01_create_schema.sql
-- Database: PostgreSQL 15+
-- =============================================================

-- Extensions
CREATE EXTENSION IF NOT EXISTS postgis;        -- Geospatial queries
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";    -- UUID generation
CREATE EXTENSION IF NOT EXISTS pg_trgm;        -- Fuzzy text search on disease names

-- =============================================================
-- REFERENCE / LOOKUP TABLES
-- =============================================================

CREATE TABLE who_regions (
    region_code     VARCHAR(10)  PRIMARY KEY,
    region_name     VARCHAR(100) NOT NULL,
    parent_region   VARCHAR(10)  REFERENCES who_regions(region_code)
);

CREATE TABLE countries (
    country_code    CHAR(3)      PRIMARY KEY,   -- ISO 3166-1 alpha-3
    country_name    VARCHAR(150) NOT NULL,
    who_region_code VARCHAR(10)  REFERENCES who_regions(region_code),
    income_group    VARCHAR(30)  CHECK (income_group IN ('Low', 'Lower-Middle', 'Upper-Middle', 'High')),
    population      BIGINT,
    geom            GEOGRAPHY(POINT, 4326)      -- Lat/Lon centroid for mapping
);

CREATE TABLE us_states (
    state_fips      CHAR(2)      PRIMARY KEY,
    state_name      VARCHAR(50)  NOT NULL,
    state_abbr      CHAR(2)      UNIQUE NOT NULL,
    census_region   VARCHAR(30),
    population      BIGINT
);

CREATE TABLE disease_categories (
    category_id     SERIAL       PRIMARY KEY,
    category_name   VARCHAR(100) NOT NULL UNIQUE,  -- e.g. 'Respiratory', 'Vector-borne'
    description     TEXT
);

CREATE TABLE diseases (
    disease_id          SERIAL       PRIMARY KEY,
    disease_name        VARCHAR(200) NOT NULL,
    icd10_code          VARCHAR(10),              -- ICD-10 classification
    who_indicator_code  VARCHAR(50),              -- e.g. 'MDG_0000000017' (WHO GHO code)
    cdc_nndss_code      VARCHAR(20),              -- CDC NNDSS disease code
    category_id         INT          REFERENCES disease_categories(category_id),
    transmission_route  VARCHAR(100),             -- Airborne, Fecal-oral, Vector, Contact, etc.
    is_notifiable_us    BOOLEAN      DEFAULT FALSE,
    is_pandemic_threat  BOOLEAN      DEFAULT FALSE,
    r0_low              NUMERIC(5,2),             -- Basic reproduction number range
    r0_high             NUMERIC(5,2),
    incubation_days_min INT,
    incubation_days_max INT,
    case_fatality_rate  NUMERIC(6,4),             -- As a decimal (0.02 = 2%)
    created_at          TIMESTAMPTZ  DEFAULT NOW()
);

CREATE INDEX idx_diseases_icd10    ON diseases(icd10_code);
CREATE INDEX idx_diseases_name_trgm ON diseases USING gin(disease_name gin_trgm_ops);

-- =============================================================
-- CORE DATA TABLES
-- =============================================================

-- Global surveillance (WHO GHO + WHO Outbreak News)
CREATE TABLE global_disease_burden (
    burden_id           BIGSERIAL    PRIMARY KEY,
    disease_id          INT          NOT NULL REFERENCES diseases(disease_id),
    country_code        CHAR(3)      NOT NULL REFERENCES countries(country_code),
    year                INT          NOT NULL,
    cases               BIGINT,
    deaths              BIGINT,
    incidence_per_100k  NUMERIC(12,4),
    mortality_per_100k  NUMERIC(12,4),
    prevalence_per_100k NUMERIC(12,4),
    who_indicator_code  VARCHAR(50),
    data_source         VARCHAR(100) DEFAULT 'WHO GHO API',
    ingested_at         TIMESTAMPTZ  DEFAULT NOW(),
    UNIQUE (disease_id, country_code, year, who_indicator_code)
);

CREATE INDEX idx_gdb_disease_year   ON global_disease_burden(disease_id, year);
CREATE INDEX idx_gdb_country_year   ON global_disease_burden(country_code, year);

-- WHO Disease Outbreak News (real-time alerts)
CREATE TABLE outbreak_alerts (
    alert_id            BIGSERIAL    PRIMARY KEY,
    who_alert_id        VARCHAR(100) UNIQUE,      -- WHO internal ID
    disease_id          INT          REFERENCES diseases(disease_id),
    disease_name_raw    VARCHAR(200),             -- As reported by WHO (before mapping)
    country_code        CHAR(3)      REFERENCES countries(country_code),
    country_name_raw    VARCHAR(150),
    alert_date          DATE         NOT NULL,
    title               TEXT,
    summary             TEXT,
    severity            VARCHAR(20)  CHECK (severity IN ('Low','Moderate','High','Critical','Unknown')),
    alert_status        VARCHAR(30)  CHECK (alert_status IN ('Active','Monitoring','Resolved','Unknown')),
    source_url          TEXT,
    ingested_at         TIMESTAMPTZ  DEFAULT NOW()
);

CREATE INDEX idx_alerts_date        ON outbreak_alerts(alert_date DESC);
CREATE INDEX idx_alerts_disease     ON outbreak_alerts(disease_id);
CREATE INDEX idx_alerts_country     ON outbreak_alerts(country_code);
CREATE INDEX idx_alerts_severity    ON outbreak_alerts(severity);

-- US-level CDC NNDSS weekly surveillance data
CREATE TABLE us_disease_surveillance (
    surveillance_id     BIGSERIAL    PRIMARY KEY,
    disease_id          INT          NOT NULL REFERENCES diseases(disease_id),
    state_fips          CHAR(2)      REFERENCES us_states(state_fips),
    mmwr_year           INT          NOT NULL,    -- CDC MMWR epidemiological year
    mmwr_week           INT          NOT NULL,    -- MMWR week (1-53)
    report_date         DATE,
    current_week_cases  INT,
    cumulative_ytd      INT,
    cumulative_prior_yr INT,
    data_source         VARCHAR(100) DEFAULT 'CDC NNDSS SODA API',
    ingested_at         TIMESTAMPTZ  DEFAULT NOW(),
    UNIQUE (disease_id, state_fips, mmwr_year, mmwr_week)
);

CREATE INDEX idx_us_surv_disease_week ON us_disease_surveillance(disease_id, mmwr_year, mmwr_week);
CREATE INDEX idx_us_surv_state       ON us_disease_surveillance(state_fips, mmwr_year);

-- US vaccination coverage (CDC SODA API)
CREATE TABLE us_vaccination_coverage (
    vax_id              BIGSERIAL    PRIMARY KEY,
    vaccine_type        VARCHAR(100) NOT NULL,
    disease_id          INT          REFERENCES diseases(disease_id),
    state_fips          CHAR(2)      REFERENCES us_states(state_fips),
    survey_year         INT          NOT NULL,
    age_group           VARCHAR(50),
    coverage_pct        NUMERIC(5,2),
    sample_size         INT,
    ci_95_lower         NUMERIC(5,2),
    ci_95_upper         NUMERIC(5,2),
    data_source         VARCHAR(100) DEFAULT 'CDC SODA API',
    ingested_at         TIMESTAMPTZ  DEFAULT NOW()
);

-- =============================================================
-- OUTBREAK CLASSIFICATION & THRESHOLDS
-- =============================================================

CREATE TABLE alert_thresholds (
    threshold_id        SERIAL       PRIMARY KEY,
    disease_id          INT          NOT NULL REFERENCES diseases(disease_id),
    country_code        CHAR(3)      REFERENCES countries(country_code),   -- NULL = global default
    state_fips          CHAR(2)      REFERENCES us_states(state_fips),
    threshold_type      VARCHAR(30)  CHECK (threshold_type IN ('Epidemic','Outbreak','Alert','Pandemic')),
    weekly_case_floor   INT,         -- Minimum cases in a week to trigger
    percent_increase    NUMERIC(6,2),-- % increase over baseline to trigger
    baseline_weeks      INT          DEFAULT 4,  -- Rolling baseline window
    created_at          TIMESTAMPTZ  DEFAULT NOW()
);

-- Triggered alerts log (populated by trigger function below)
CREATE TABLE generated_alerts (
    gen_alert_id        BIGSERIAL    PRIMARY KEY,
    threshold_id        INT          NOT NULL REFERENCES alert_thresholds(threshold_id),
    disease_id          INT          NOT NULL REFERENCES diseases(disease_id),
    alert_scope         VARCHAR(10)  CHECK (alert_scope IN ('Global','US')),
    location_key        VARCHAR(10),             -- country_code or state_fips
    alert_week_start    DATE,
    observed_cases      INT,
    baseline_cases      NUMERIC(10,2),
    pct_increase        NUMERIC(8,2),
    alert_level         VARCHAR(20),
    triggered_at        TIMESTAMPTZ  DEFAULT NOW()
);

-- =============================================================
-- DATA INGESTION LOG
-- =============================================================

CREATE TABLE ingestion_log (
    log_id              BIGSERIAL    PRIMARY KEY,
    source_name         VARCHAR(100) NOT NULL,   -- 'WHO GHO', 'CDC NNDSS', 'WHO DON', etc.
    endpoint_url        TEXT,
    records_fetched     INT,
    records_inserted    INT,
    records_updated     INT,
    records_failed      INT          DEFAULT 0,
    status              VARCHAR(20)  CHECK (status IN ('success','partial','failed')),
    error_message       TEXT,
    started_at          TIMESTAMPTZ,
    completed_at        TIMESTAMPTZ  DEFAULT NOW()
);

-- =============================================================
-- MATERIALIZED VIEWS (pre-aggregated for Power BI performance)
-- =============================================================

-- Global 5-year rolling burden summary per disease per country
CREATE MATERIALIZED VIEW mv_global_burden_summary AS
SELECT
    d.disease_name,
    d.icd10_code,
    dc.category_name,
    c.country_name,
    c.who_region_code,
    wr.region_name          AS who_region_name,
    c.income_group,
    gdb.year,
    gdb.cases,
    gdb.deaths,
    gdb.incidence_per_100k,
    gdb.mortality_per_100k,
    -- 3-year moving average
    AVG(gdb.incidence_per_100k) OVER (
        PARTITION BY gdb.disease_id, gdb.country_code
        ORDER BY gdb.year
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ) AS incidence_3yr_avg,
    -- Year-over-year change
    LAG(gdb.incidence_per_100k, 1) OVER (
        PARTITION BY gdb.disease_id, gdb.country_code ORDER BY gdb.year
    ) AS incidence_prior_year,
    ROUND(
        (gdb.incidence_per_100k - LAG(gdb.incidence_per_100k, 1) OVER (
            PARTITION BY gdb.disease_id, gdb.country_code ORDER BY gdb.year
        )) / NULLIF(LAG(gdb.incidence_per_100k, 1) OVER (
            PARTITION BY gdb.disease_id, gdb.country_code ORDER BY gdb.year
        ), 0) * 100, 2
    ) AS yoy_change_pct
FROM global_disease_burden gdb
JOIN diseases       d  ON d.disease_id   = gdb.disease_id
JOIN disease_categories dc ON dc.category_id = d.category_id
JOIN countries      c  ON c.country_code  = gdb.country_code
JOIN who_regions   wr  ON wr.region_code  = c.who_region_code;

CREATE UNIQUE INDEX idx_mv_gbs ON mv_global_burden_summary(disease_name, country_name, year);

-- US weekly trend with 7-week rolling baseline
CREATE MATERIALIZED VIEW mv_us_weekly_trends AS
SELECT
    d.disease_name,
    s.state_name,
    s.census_region,
    uds.mmwr_year,
    uds.mmwr_week,
    uds.report_date,
    uds.current_week_cases,
    uds.cumulative_ytd,
    -- 4-week rolling average
    ROUND(AVG(uds.current_week_cases) OVER (
        PARTITION BY uds.disease_id, uds.state_fips, uds.mmwr_year
        ORDER BY uds.mmwr_week
        ROWS BETWEEN 3 PRECEDING AND CURRENT ROW
    ), 1) AS rolling_4wk_avg,
    -- Rank states by case burden this year-week
    RANK() OVER (
        PARTITION BY uds.disease_id, uds.mmwr_year, uds.mmwr_week
        ORDER BY uds.current_week_cases DESC
    ) AS state_rank_this_week,
    -- Cases per 100k using state population
    ROUND(uds.current_week_cases::NUMERIC / NULLIF(s.population, 0) * 100000, 4)
        AS cases_per_100k
FROM us_disease_surveillance uds
JOIN diseases   d ON d.disease_id  = uds.disease_id
JOIN us_states  s ON s.state_fips  = uds.state_fips;

CREATE INDEX idx_mv_uwt_disease ON mv_us_weekly_trends(disease_name, mmwr_year, mmwr_week);

COMMENT ON MATERIALIZED VIEW mv_global_burden_summary IS
    'Refresh with: REFRESH MATERIALIZED VIEW CONCURRENTLY mv_global_burden_summary';
COMMENT ON MATERIALIZED VIEW mv_us_weekly_trends IS
    'Refresh with: REFRESH MATERIALIZED VIEW CONCURRENTLY mv_us_weekly_trends';
