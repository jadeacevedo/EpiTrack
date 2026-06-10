-- =============================================================
-- EpiTrack: Advanced Analytical Queries
-- File: 03_analytical_queries.sql
-- =============================================================

-- ─────────────────────────────────────────────────────────────
-- QUERY 1: Global Disease Burden Ranking with Regional Context
-- Uses: Window functions, CTEs, ranking
-- ─────────────────────────────────────────────────────────────
WITH ranked_burden AS (
    SELECT
        d.disease_name,
        dc.category_name,
        c.who_region_code,
        wr.region_name,
        c.income_group,
        SUM(gdb.deaths)             AS total_deaths,
        SUM(gdb.cases)              AS total_cases,
        AVG(gdb.mortality_per_100k) AS avg_mortality_rate,
        RANK() OVER (
            PARTITION BY c.who_region_code
            ORDER BY SUM(gdb.deaths) DESC
        ) AS rank_in_region,
        RANK() OVER (
            ORDER BY SUM(gdb.deaths) DESC
        ) AS global_rank
    FROM global_disease_burden gdb
    JOIN diseases          d  ON d.disease_id   = gdb.disease_id
    JOIN disease_categories dc ON dc.category_id = d.category_id
    JOIN countries         c  ON c.country_code  = gdb.country_code
    JOIN who_regions      wr  ON wr.region_code  = c.who_region_code
    WHERE gdb.year >= EXTRACT(YEAR FROM NOW()) - 5  -- Last 5 years
    GROUP BY d.disease_name, dc.category_name, c.who_region_code, wr.region_name, c.income_group
)
SELECT *
FROM ranked_burden
WHERE rank_in_region <= 5   -- Top 5 diseases per WHO region
ORDER BY who_region_code, rank_in_region;


-- ─────────────────────────────────────────────────────────────
-- QUERY 2: Epidemic Threshold Detection — US States
-- Identifies weeks where cases exceeded 2SD above 6-week baseline
-- Uses: Window functions with RANGE, CASE, CTEs
-- ─────────────────────────────────────────────────────────────
WITH weekly_baselines AS (
    SELECT
        uds.disease_id,
        uds.state_fips,
        uds.mmwr_year,
        uds.mmwr_week,
        uds.current_week_cases,
        AVG(uds.current_week_cases) OVER w6 AS baseline_mean,
        STDDEV(uds.current_week_cases) OVER w6 AS baseline_std,
        PERCENT_RANK() OVER (
            PARTITION BY uds.disease_id, uds.state_fips, uds.mmwr_year
            ORDER BY uds.current_week_cases
        ) AS percentile_rank
    FROM us_disease_surveillance uds
    WINDOW w6 AS (
        PARTITION BY uds.disease_id, uds.state_fips
        ORDER BY uds.mmwr_year, uds.mmwr_week
        ROWS BETWEEN 6 PRECEDING AND 1 PRECEDING
    )
),
flagged AS (
    SELECT
        d.disease_name,
        s.state_name,
        s.state_abbr,
        wb.mmwr_year,
        wb.mmwr_week,
        wb.current_week_cases,
        ROUND(wb.baseline_mean, 1) AS baseline_mean,
        ROUND(wb.baseline_std, 1)  AS baseline_std,
        ROUND(
            (wb.current_week_cases - wb.baseline_mean) / NULLIF(wb.baseline_std, 0),
            2
        ) AS z_score,
        CASE
            WHEN wb.current_week_cases > wb.baseline_mean + 3 * COALESCE(wb.baseline_std, 0)
                THEN 'EPIDEMIC THRESHOLD EXCEEDED'
            WHEN wb.current_week_cases > wb.baseline_mean + 2 * COALESCE(wb.baseline_std, 0)
                THEN 'OUTBREAK ALERT'
            WHEN wb.current_week_cases > wb.baseline_mean + wb.baseline_std
                THEN 'ELEVATED — MONITOR'
            ELSE 'NORMAL'
        END AS alert_status
    FROM weekly_baselines wb
    JOIN diseases  d ON d.disease_id = wb.disease_id
    JOIN us_states s ON s.state_fips = wb.state_fips
    WHERE wb.current_week_cases > wb.baseline_mean + wb.baseline_std
)
SELECT * FROM flagged
ORDER BY z_score DESC
LIMIT 100;


-- ─────────────────────────────────────────────────────────────
-- QUERY 3: Disease Transmission Network (Contact Tracing Graph)
-- Recursive CTE traversing outbreak chains
-- Uses: Recursive CTE
-- ─────────────────────────────────────────────────────────────
-- NOTE: This query works on the outbreak_alerts table, modeling
--       a WHO DON outbreak "chain" via date proximity and country links.
WITH RECURSIVE outbreak_chain AS (
    -- Anchor: first recorded alert for each disease per region
    SELECT
        oa.alert_id,
        oa.disease_id,
        oa.country_code,
        oa.alert_date,
        oa.severity,
        0               AS generation,
        ARRAY[oa.alert_id] AS chain
    FROM outbreak_alerts oa
    WHERE oa.alert_date = (
        SELECT MIN(oa2.alert_date)
        FROM outbreak_alerts oa2
        WHERE oa2.disease_id = oa.disease_id
    )

    UNION ALL

    -- Recursive: find geographically/temporally linked alerts
    SELECT
        next_alert.alert_id,
        next_alert.disease_id,
        next_alert.country_code,
        next_alert.alert_date,
        next_alert.severity,
        chain_anchor.generation + 1,
        chain_anchor.chain || next_alert.alert_id
    FROM outbreak_chain chain_anchor
    JOIN outbreak_alerts next_alert
        ON  next_alert.disease_id  = chain_anchor.disease_id
        AND next_alert.alert_date   > chain_anchor.alert_date
        AND next_alert.alert_date  <= chain_anchor.alert_date + INTERVAL '90 days'
        AND next_alert.country_code != chain_anchor.country_code
        AND next_alert.alert_id    != ALL(chain_anchor.chain)
    WHERE chain_anchor.generation < 10  -- Safety depth limit
)
SELECT
    oc.generation        AS spread_generation,
    d.disease_name,
    origin.country_name  AS origin_country,
    curr.country_name    AS current_country,
    oc.alert_date,
    oc.severity,
    array_length(oc.chain, 1) AS countries_in_chain
FROM outbreak_chain oc
JOIN diseases  d     ON d.disease_id   = oc.disease_id
JOIN countries curr  ON curr.country_code = oc.country_code
JOIN countries origin ON origin.country_code = (
    SELECT oa3.country_code FROM outbreak_alerts oa3
    WHERE oa3.alert_id = oc.chain[1]
)
ORDER BY d.disease_name, oc.generation, oc.alert_date;


-- ─────────────────────────────────────────────────────────────
-- QUERY 4: Vaccination Coverage vs. Disease Incidence Correlation
-- Uses: Window functions, JOIN across surveillance tables
-- ─────────────────────────────────────────────────────────────
SELECT
    d.disease_name,
    s.state_name,
    s.census_region,
    uvc.survey_year                                AS year,
    uvc.vaccine_type,
    uvc.coverage_pct,
    uvc.ci_95_lower,
    uvc.ci_95_upper,
    SUM(uds.current_week_cases)                    AS annual_cases,
    ROUND(
        SUM(uds.current_week_cases)::NUMERIC
        / NULLIF(s.population, 0) * 100000, 4
    )                                              AS annual_incidence_per_100k,
    -- Correlation signal: low coverage + high incidence = intervention target
    CASE
        WHEN uvc.coverage_pct < 70
         AND SUM(uds.current_week_cases)::NUMERIC
             / NULLIF(s.population, 0) * 100000 > 5
         THEN 'HIGH PRIORITY — Low vax + High incidence'
        WHEN uvc.coverage_pct < 85
         THEN 'MODERATE PRIORITY — Suboptimal coverage'
        ELSE 'ADEQUATE — Monitor annually'
    END                                            AS intervention_priority
FROM us_vaccination_coverage uvc
JOIN diseases            d  ON d.disease_id   = uvc.disease_id
JOIN us_states           s  ON s.state_fips   = uvc.state_fips
JOIN us_disease_surveillance uds
    ON  uds.disease_id  = uvc.disease_id
    AND uds.state_fips  = uvc.state_fips
    AND uds.mmwr_year   = uvc.survey_year
GROUP BY
    d.disease_name, s.state_name, s.census_region,
    uvc.survey_year, uvc.vaccine_type, uvc.coverage_pct,
    uvc.ci_95_lower, uvc.ci_95_upper, s.population
ORDER BY intervention_priority DESC, annual_incidence_per_100k DESC;


-- ─────────────────────────────────────────────────────────────
-- QUERY 5: Outbreak Velocity — How Fast Is It Spreading?
-- Doubling time calculation per country per outbreak
-- Uses: Window functions, math functions
-- ─────────────────────────────────────────────────────────────
WITH yearly_cases AS (
    SELECT
        gdb.disease_id,
        gdb.country_code,
        gdb.year,
        SUM(gdb.cases) AS annual_cases,
        LAG(SUM(gdb.cases)) OVER (
            PARTITION BY gdb.disease_id, gdb.country_code
            ORDER BY gdb.year
        ) AS prior_year_cases
    FROM global_disease_burden gdb
    GROUP BY gdb.disease_id, gdb.country_code, gdb.year
),
with_velocity AS (
    SELECT
        yc.*,
        -- Growth rate (r)
        ROUND(
            (yc.annual_cases::NUMERIC / NULLIF(yc.prior_year_cases, 0)) - 1,
            4
        ) AS growth_rate,
        -- Doubling time = ln(2) / ln(1 + r)
        CASE
            WHEN yc.annual_cases > yc.prior_year_cases AND yc.prior_year_cases > 0
            THEN ROUND(
                LN(2) / NULLIF(LN(yc.annual_cases::NUMERIC / yc.prior_year_cases), 0),
                2
            )
            ELSE NULL
        END AS doubling_time_years
    FROM yearly_cases yc
    WHERE yc.prior_year_cases IS NOT NULL
)
SELECT
    d.disease_name,
    c.country_name,
    wr.region_name  AS who_region,
    wv.year,
    wv.annual_cases,
    wv.prior_year_cases,
    ROUND(wv.growth_rate * 100, 2) AS growth_rate_pct,
    wv.doubling_time_years,
    CASE
        WHEN wv.doubling_time_years <= 0.5 THEN 'EXPLOSIVE — doubles every 6 months'
        WHEN wv.doubling_time_years <= 1   THEN 'RAPID — doubles yearly'
        WHEN wv.doubling_time_years <= 3   THEN 'MODERATE — doubling in 1-3 years'
        WHEN wv.doubling_time_years > 3    THEN 'SLOW — low transmission velocity'
        ELSE 'DECLINING'
    END AS velocity_class
FROM with_velocity wv
JOIN diseases    d  ON d.disease_id  = wv.disease_id
JOIN countries   c  ON c.country_code = wv.country_code
JOIN who_regions wr ON wr.region_code = c.who_region_code
WHERE wv.doubling_time_years IS NOT NULL
  AND wv.annual_cases > 100            -- Exclude noise from tiny case counts
ORDER BY wv.doubling_time_years ASC NULLS LAST
LIMIT 50;


-- ─────────────────────────────────────────────────────────────
-- QUERY 6: Seasonal Pattern Analysis (US Weekly Data)
-- Uses: EXTRACT, window functions, aggregation
-- ─────────────────────────────────────────────────────────────
SELECT
    d.disease_name,
    uds.mmwr_week,
    -- "Epidemiological quarter" of the year
    CASE
        WHEN uds.mmwr_week BETWEEN 1  AND 13 THEN 'Q1 (Jan–Mar)'
        WHEN uds.mmwr_week BETWEEN 14 AND 26 THEN 'Q2 (Apr–Jun)'
        WHEN uds.mmwr_week BETWEEN 27 AND 39 THEN 'Q3 (Jul–Sep)'
        ELSE                                       'Q4 (Oct–Dec)'
    END AS epi_quarter,
    AVG(uds.current_week_cases)  AS avg_cases_this_week,
    MAX(uds.current_week_cases)  AS peak_cases_recorded,
    MIN(uds.current_week_cases)  AS min_cases_recorded,
    -- How does this week compare to annual average?
    ROUND(
        AVG(uds.current_week_cases) / NULLIF(
            AVG(AVG(uds.current_week_cases)) OVER (
                PARTITION BY uds.disease_id
            ), 0
        ), 3
    ) AS seasonal_index   -- >1 = above-average season, <1 = below
FROM us_disease_surveillance uds
JOIN diseases d ON d.disease_id = uds.disease_id
GROUP BY d.disease_name, uds.disease_id, uds.mmwr_week
ORDER BY d.disease_name, uds.mmwr_week;


-- ─────────────────────────────────────────────────────────────
-- QUERY 7: Cross-Disease Co-occurrence — Which Diseases
--          Outbreak in the Same Country/Year?
-- Uses: Self-join, JSON aggregation
-- ─────────────────────────────────────────────────────────────
SELECT
    a.country_name,
    a.year,
    COUNT(DISTINCT gdb.disease_id)  AS disease_count,
    -- Pack disease list into JSON for Power BI tooltips
    JSON_AGG(
        JSON_BUILD_OBJECT(
            'disease', d.disease_name,
            'cases',   gdb.cases,
            'deaths',  gdb.deaths,
            'category', dc.category_name
        ) ORDER BY gdb.cases DESC
    )                               AS co_occurring_diseases,
    SUM(gdb.cases)                  AS total_cases_all_diseases,
    SUM(gdb.deaths)                 AS total_deaths_all_diseases
FROM global_disease_burden gdb
JOIN (
    -- Countries + years with at least 2 simultaneous disease burdens
    SELECT country_code, year, country_name
    FROM global_disease_burden gdb2
    JOIN countries c ON c.country_code = gdb2.country_code
    GROUP BY gdb2.country_code, gdb2.year, c.country_name
    HAVING COUNT(DISTINCT gdb2.disease_id) >= 2
) a ON a.country_code = gdb.country_code AND a.year = gdb.year
JOIN diseases           d  ON d.disease_id   = gdb.disease_id
JOIN disease_categories dc ON dc.category_id = d.category_id
JOIN countries          c  ON c.country_code  = gdb.country_code
GROUP BY a.country_name, a.year
HAVING COUNT(DISTINCT gdb.disease_id) >= 2
ORDER BY disease_count DESC, total_deaths_all_diseases DESC;
