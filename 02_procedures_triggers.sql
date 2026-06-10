-- =============================================================
-- EpiTrack: Stored Procedures, Functions & Triggers
-- File: 02_procedures_triggers.sql
-- =============================================================

-- =============================================================
-- FUNCTION: Calculate R0 estimate from case generation data
-- Uses the Wallinga-Lipsitch method approximation
-- =============================================================
CREATE OR REPLACE FUNCTION calculate_r0_estimate(
    p_disease_id        INT,
    p_country_code      CHAR(3),
    p_start_year        INT,
    p_end_year          INT
)
RETURNS TABLE (
    year                INT,
    total_cases         BIGINT,
    growth_rate         NUMERIC(10,4),
    r0_estimate         NUMERIC(8,4),
    interpretation      TEXT
)
LANGUAGE plpgsql AS $$
DECLARE
    v_incubation_days   NUMERIC;
BEGIN
    SELECT (incubation_days_min + incubation_days_max) / 2.0
    INTO v_incubation_days
    FROM diseases
    WHERE disease_id = p_disease_id;

    RETURN QUERY
    WITH yearly AS (
        SELECT
            gdb.year,
            SUM(gdb.cases) AS total_cases
        FROM global_disease_burden gdb
        WHERE gdb.disease_id   = p_disease_id
          AND gdb.country_code = p_country_code
          AND gdb.year BETWEEN p_start_year AND p_end_year
        GROUP BY gdb.year
    ),
    with_growth AS (
        SELECT
            y.year,
            y.total_cases,
            ROUND(
                (y.total_cases::NUMERIC / NULLIF(LAG(y.total_cases) OVER (ORDER BY y.year), 0)) - 1,
                4
            ) AS growth_rate
        FROM yearly y
    )
    SELECT
        wg.year,
        wg.total_cases,
        wg.growth_rate,
        -- R0 ≈ 1 + r * T  (r = growth rate, T = generation time in years)
        ROUND(
            1 + (wg.growth_rate * (COALESCE(v_incubation_days, 14) / 365.0)),
            4
        ) AS r0_estimate,
        CASE
            WHEN 1 + (wg.growth_rate * (COALESCE(v_incubation_days, 14) / 365.0)) < 1.0
                THEN 'Declining — herd immunity or effective control'
            WHEN 1 + (wg.growth_rate * (COALESCE(v_incubation_days, 14) / 365.0)) BETWEEN 1.0 AND 1.5
                THEN 'Growing slowly — monitoring required'
            WHEN 1 + (wg.growth_rate * (COALESCE(v_incubation_days, 14) / 365.0)) BETWEEN 1.5 AND 3.0
                THEN 'Active outbreak — intervention recommended'
            ELSE 'High transmission — epidemic conditions'
        END AS interpretation
    FROM with_growth wg
    WHERE wg.growth_rate IS NOT NULL;
END;
$$;

-- =============================================================
-- FUNCTION: Detect outbreak hotspots (cases 2SD above baseline)
-- =============================================================
CREATE OR REPLACE FUNCTION detect_us_hotspots(
    p_disease_id    INT,
    p_mmwr_year     INT,
    p_mmwr_week     INT,
    p_baseline_weeks INT DEFAULT 6
)
RETURNS TABLE (
    state_name          VARCHAR(50),
    state_abbr          CHAR(2),
    current_cases       INT,
    baseline_mean       NUMERIC(10,2),
    baseline_stddev     NUMERIC(10,2),
    z_score             NUMERIC(8,2),
    alert_level         TEXT,
    cases_per_100k      NUMERIC(10,4)
)
LANGUAGE plpgsql AS $$
BEGIN
    RETURN QUERY
    WITH baseline AS (
        SELECT
            uds.state_fips,
            AVG(uds.current_week_cases)    AS mean_cases,
            STDDEV(uds.current_week_cases) AS std_cases
        FROM us_disease_surveillance uds
        WHERE uds.disease_id = p_disease_id
          AND uds.mmwr_year  = p_mmwr_year
          AND uds.mmwr_week  < p_mmwr_week
          AND uds.mmwr_week  >= p_mmwr_week - p_baseline_weeks
        GROUP BY uds.state_fips
    ),
    current_week AS (
        SELECT
            uds.state_fips,
            uds.current_week_cases
        FROM us_disease_surveillance uds
        WHERE uds.disease_id = p_disease_id
          AND uds.mmwr_year  = p_mmwr_year
          AND uds.mmwr_week  = p_mmwr_week
    )
    SELECT
        s.state_name,
        s.state_abbr,
        cw.current_week_cases,
        ROUND(b.mean_cases, 2),
        ROUND(b.std_cases, 2),
        ROUND(
            (cw.current_week_cases - b.mean_cases) / NULLIF(b.std_cases, 0),
            2
        ) AS z_score,
        CASE
            WHEN (cw.current_week_cases - b.mean_cases) / NULLIF(b.std_cases, 0) >= 3
                THEN '🔴 CRITICAL — >3 SD above baseline'
            WHEN (cw.current_week_cases - b.mean_cases) / NULLIF(b.std_cases, 0) >= 2
                THEN '🟠 HIGH — 2-3 SD above baseline'
            WHEN (cw.current_week_cases - b.mean_cases) / NULLIF(b.std_cases, 0) >= 1
                THEN '🟡 ELEVATED — 1-2 SD above baseline'
            ELSE '🟢 NORMAL — within baseline range'
        END AS alert_level,
        ROUND(
            cw.current_week_cases::NUMERIC / NULLIF(s.population, 0) * 100000,
            4
        ) AS cases_per_100k
    FROM current_week cw
    JOIN baseline     b ON b.state_fips = cw.state_fips
    JOIN us_states    s ON s.state_fips  = cw.state_fips
    ORDER BY z_score DESC NULLS LAST;
END;
$$;

-- =============================================================
-- FUNCTION: Epidemic curve — weekly case trajectory
-- =============================================================
CREATE OR REPLACE FUNCTION get_epidemic_curve(
    p_disease_id    INT,
    p_country_code  CHAR(3)  DEFAULT NULL,
    p_state_fips    CHAR(2)  DEFAULT NULL,
    p_start_date    DATE     DEFAULT CURRENT_DATE - INTERVAL '2 years',
    p_end_date      DATE     DEFAULT CURRENT_DATE
)
RETURNS TABLE (
    period_label        TEXT,
    period_start        DATE,
    total_cases         BIGINT,
    rolling_avg_4wk     NUMERIC(12,2),
    pct_change_vs_prev  NUMERIC(8,2),
    data_source         TEXT
)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_state_fips IS NOT NULL THEN
        -- US weekly CDC data
        RETURN QUERY
        WITH weekly AS (
            SELECT
                ('MMWR ' || uds.mmwr_year || '-W' || LPAD(uds.mmwr_week::TEXT, 2, '0')) AS period_label,
                uds.report_date::DATE AS period_start,
                SUM(uds.current_week_cases)::BIGINT AS total_cases,
                uds.data_source
            FROM us_disease_surveillance uds
            WHERE uds.disease_id = p_disease_id
              AND uds.state_fips  = p_state_fips
              AND uds.report_date BETWEEN p_start_date AND p_end_date
            GROUP BY 1, 2, uds.mmwr_year, uds.mmwr_week, uds.data_source
            ORDER BY 2
        )
        SELECT
            w.period_label,
            w.period_start,
            w.total_cases,
            ROUND(AVG(w.total_cases) OVER (
                ORDER BY w.period_start
                ROWS BETWEEN 3 PRECEDING AND CURRENT ROW
            ), 2) AS rolling_avg_4wk,
            ROUND(
                (w.total_cases::NUMERIC / NULLIF(
                    LAG(w.total_cases) OVER (ORDER BY w.period_start), 0
                ) - 1) * 100, 2
            ) AS pct_change_vs_prev,
            w.data_source
        FROM weekly w;
    ELSE
        -- Global annual WHO GHO data
        RETURN QUERY
        WITH annual AS (
            SELECT
                gdb.year::TEXT          AS period_label,
                MAKE_DATE(gdb.year, 1, 1) AS period_start,
                SUM(gdb.cases)::BIGINT  AS total_cases,
                gdb.data_source
            FROM global_disease_burden gdb
            WHERE gdb.disease_id   = p_disease_id
              AND (p_country_code IS NULL OR gdb.country_code = p_country_code)
              AND MAKE_DATE(gdb.year, 1, 1) BETWEEN p_start_date AND p_end_date
            GROUP BY gdb.year, gdb.data_source
            ORDER BY 1
        )
        SELECT
            a.period_label,
            a.period_start,
            a.total_cases,
            ROUND(AVG(a.total_cases) OVER (
                ORDER BY a.period_start
                ROWS BETWEEN 3 PRECEDING AND CURRENT ROW
            ), 2) AS rolling_avg_4wk,
            ROUND(
                (a.total_cases::NUMERIC / NULLIF(
                    LAG(a.total_cases) OVER (ORDER BY a.period_start), 0
                ) - 1) * 100, 2
            ) AS pct_change_vs_prev,
            a.data_source
        FROM annual a;
    END IF;
END;
$$;

-- =============================================================
-- TRIGGER: Auto-generate alerts when new surveillance data
--          exceeds defined thresholds
-- =============================================================
CREATE OR REPLACE FUNCTION trg_check_alert_thresholds()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_threshold         RECORD;
    v_baseline_cases    NUMERIC;
    v_pct_increase      NUMERIC;
BEGIN
    FOR v_threshold IN
        SELECT *
        FROM alert_thresholds at2
        WHERE at2.disease_id  = NEW.disease_id
          AND (at2.state_fips = NEW.state_fips OR at2.state_fips IS NULL)
    LOOP
        -- Calculate rolling baseline
        SELECT AVG(current_week_cases)
        INTO v_baseline_cases
        FROM us_disease_surveillance
        WHERE disease_id = NEW.disease_id
          AND state_fips = NEW.state_fips
          AND mmwr_year  = NEW.mmwr_year
          AND mmwr_week  < NEW.mmwr_week
          AND mmwr_week  >= NEW.mmwr_week - v_threshold.baseline_weeks;

        IF v_baseline_cases IS NOT NULL AND v_baseline_cases > 0 THEN
            v_pct_increase := ((NEW.current_week_cases - v_baseline_cases) / v_baseline_cases) * 100;

            -- Fire alert if threshold crossed
            IF (v_threshold.weekly_case_floor IS NOT NULL
                    AND NEW.current_week_cases >= v_threshold.weekly_case_floor)
               OR (v_threshold.percent_increase IS NOT NULL
                    AND v_pct_increase >= v_threshold.percent_increase)
            THEN
                INSERT INTO generated_alerts (
                    threshold_id, disease_id, alert_scope, location_key,
                    alert_week_start, observed_cases, baseline_cases, pct_increase, alert_level
                ) VALUES (
                    v_threshold.threshold_id, NEW.disease_id, 'US', NEW.state_fips,
                    NEW.report_date, NEW.current_week_cases, ROUND(v_baseline_cases, 2),
                    ROUND(v_pct_increase, 2),
                    CASE
                        WHEN v_pct_increase >= 300 THEN 'Critical'
                        WHEN v_pct_increase >= 150 THEN 'High'
                        WHEN v_pct_increase >= 75  THEN 'Moderate'
                        ELSE 'Low'
                    END
                )
                ON CONFLICT DO NOTHING;

                RAISE NOTICE 'ALERT: % cases of disease_id=% in state=% (% %% above baseline)',
                    NEW.current_week_cases, NEW.disease_id, NEW.state_fips,
                    ROUND(v_pct_increase, 1), v_threshold.threshold_type;
            END IF;
        END IF;
    END LOOP;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_us_surveillance_alert
AFTER INSERT OR UPDATE ON us_disease_surveillance
FOR EACH ROW EXECUTE FUNCTION trg_check_alert_thresholds();

-- =============================================================
-- TRIGGER: Log ingestion timestamps on outbreak_alerts
-- =============================================================
CREATE OR REPLACE FUNCTION trg_set_ingested_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    NEW.ingested_at := NOW();
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_outbreak_alert_timestamp
BEFORE INSERT ON outbreak_alerts
FOR EACH ROW EXECUTE FUNCTION trg_set_ingested_at();

-- =============================================================
-- PROCEDURE: Refresh all materialized views
-- =============================================================
CREATE OR REPLACE PROCEDURE refresh_all_views()
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE 'Refreshing mv_global_burden_summary...';
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_global_burden_summary;

    RAISE NOTICE 'Refreshing mv_us_weekly_trends...';
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_us_weekly_trends;

    RAISE NOTICE 'All views refreshed at %', NOW();
END;
$$;
