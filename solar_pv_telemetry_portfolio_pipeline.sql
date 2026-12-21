-- ============================================================================
-- PROJECT: Solar PV Portfolio Telemetry Audit, Efficiency Modeling & GIS Export
-- DATA SOURCE: NREL PVDAQ Open Dataset (660,496 1-minute records | 2015)
-- SITES: 1200 (BWI Hilton, MD), 1220 (Port Chester, NY),
--        1303 (Cocoa Benchmark, FL), 4901 (NIST Canopy 1, MD)
-- ENGINE: PostgreSQL 18
-- ============================================================================

-- ----------------------------------------------------------------------------
-- STEP 1: SCHEMA DESIGN & INGESTION VERIFICATION
-- ----------------------------------------------------------------------------
-- Reference schema for metadata and 1-minute telemetry tables:
/*
CREATE TABLE IF NOT EXISTS sites (
    system_id INTEGER PRIMARY KEY,
    system_public_name TEXT NOT NULL,
    site_location TEXT NOT NULL,
    latitude NUMERIC(9, 6) NOT NULL,
    longitude NUMERIC(9, 6) NOT NULL,
    dc_capacity_kw NUMERIC(10, 2)
);

CREATE TABLE IF NOT EXISTS sensor_logs (
    system_id INTEGER REFERENCES sites(system_id),
    measured_on TIMESTAMP NOT NULL,
    ac_power_w NUMERIC(12, 4),
    dc_power_w NUMERIC(12, 4),
    irradiance_wm2 NUMERIC(12, 4),
    module_temp_c NUMERIC(8, 2)
);
*/

-- Verify row coverage across all 4 installations
SELECT
    s.system_id,
    s.system_public_name,
    s.site_location,
    s.dc_capacity_kw,
    COUNT(l.measured_on) AS raw_row_count,
    MIN(l.measured_on) AS first_reading,
    MAX(l.measured_on) AS last_reading
FROM sites s
LEFT JOIN sensor_logs l ON s.system_id = l.system_id
GROUP BY s.system_id, s.system_public_name, s.site_location, s.dc_capacity_kw
ORDER BY s.system_id;


-- ----------------------------------------------------------------------------
-- STEP 2: SENSOR FAULT AUDIT & CLEANED TELEMETRY VIEW
-- ----------------------------------------------------------------------------
-- Standardizes night-time sensor noise, negative-power meter drift, and
-- physically implausible irradiance spikes into a reusable analytics view.

CREATE OR REPLACE VIEW cleaned_sensor_logs AS
SELECT
    l.system_id,
    s.system_public_name,
    s.site_location,
    s.latitude,
    s.longitude,
    s.dc_capacity_kw,
    l.measured_on,
    CASE
        WHEN l.ac_power_w < 0 THEN 0
        ELSE l.ac_power_w
    END AS clean_ac_power_w,
    CASE
        WHEN l.dc_power_w < 0 THEN 0
        ELSE l.dc_power_w
    END AS clean_dc_power_w,
    CASE
        WHEN l.irradiance_wm2 < 0 OR l.irradiance_wm2 > 1500 THEN NULL
        ELSE l.irradiance_wm2
    END AS clean_irradiance_wm2,
    l.module_temp_c
FROM sensor_logs l
JOIN sites s ON l.system_id = s.system_id;

-- Diagnostic check on Site 4901 (NIST Canopy 1) channel units & non-null coverage
SELECT
    COUNT(*) AS total_rows,
    COUNT(clean_ac_power_w) AS ac_rows,
    COUNT(clean_dc_power_w) AS dc_rows,
    COUNT(clean_irradiance_wm2) AS irr_rows,
    COUNT(module_temp_c) AS temp_rows,
    MAX(clean_ac_power_w) AS max_ac_kw,
    MAX(clean_dc_power_w) AS max_dc_kw,
    MAX(clean_irradiance_wm2) AS max_irr_mv
FROM cleaned_sensor_logs
WHERE system_id = 4901;


-- ----------------------------------------------------------------------------
-- STEP 3: PANEL EFFICIENCY, INVERTER CONVERSION & CLIPPING ANALYSIS
-- ----------------------------------------------------------------------------
-- Note: Site 4901 logs power in kW and irradiance via an uncalibrated
-- pyranometer millivolt channel (max 12.11 mV; ~8.0x calibration factor).

-- 3A. Monthly Inverter Efficiency & Performance Ratio (Site 4901)
WITH daytime_metrics AS (
    SELECT
        system_id,
        system_public_name,
        DATE_TRUNC('month', measured_on)::DATE AS month_start,
        clean_irradiance_wm2,
        clean_dc_power_w AS clean_dc_power_kw,
        clean_ac_power_w AS clean_ac_power_kw,
        module_temp_c,
        dc_capacity_kw
    FROM cleaned_sensor_logs
    WHERE system_id = 4901
      AND clean_irradiance_wm2 > 0.1
      AND clean_dc_power_w > 10
)
SELECT
    system_id,
    system_public_name,
    month_start,
    COUNT(*) AS daytime_readings,
    ROUND(AVG(module_temp_c), 1) AS avg_panel_temp_c,
    ROUND(AVG(clean_irradiance_wm2), 3) AS avg_irradiance_mv,
    ROUND(AVG((clean_ac_power_kw / clean_dc_power_kw) * 100), 2) AS inverter_efficiency_pct,
    ROUND(AVG((clean_ac_power_kw / (dc_capacity_kw * clean_irradiance_wm2)) * 100), 2) AS raw_pr_pct,
    ROUND(AVG((clean_ac_power_kw / (dc_capacity_kw * clean_irradiance_wm2)) * 100 * 8.0), 2) AS calibrated_pr_pct
FROM daytime_metrics
GROUP BY system_id, system_public_name, month_start
ORDER BY month_start;

-- 3B. Seasonal Midday Output & Inverter Clipping Comparison (Sites 1200, 1220, 4901)
-- Normalizes mixed power units: Watts (Sites 1200, 1220) vs. kW (Site 4901)
SELECT
    system_id,
    system_public_name,
    site_location,
    CASE
        WHEN EXTRACT(MONTH FROM measured_on) IN (12, 1, 2) THEN 'Winter'
        WHEN EXTRACT(MONTH FROM measured_on) IN (3, 4, 5) THEN 'Spring'
        WHEN EXTRACT(MONTH FROM measured_on) IN (6, 7, 8) THEN 'Summer'
        ELSE 'Fall'
    END AS season,
    ROUND(AVG(CASE WHEN system_id = 4901 THEN clean_ac_power_w ELSE clean_ac_power_w / 1000.0 END), 2) AS avg_midday_ac_kw,
    ROUND(MAX(CASE WHEN system_id = 4901 THEN clean_ac_power_w ELSE clean_ac_power_w / 1000.0 END), 2) AS peak_ac_kw
FROM cleaned_sensor_logs
WHERE system_id IN (1200, 1220, 4901)
  AND EXTRACT(HOUR FROM measured_on) BETWEEN 11 AND 14
GROUP BY system_id, system_public_name, site_location, season
ORDER BY system_id, season;


-- ----------------------------------------------------------------------------
-- STEP 4: DIRT BUILDUP (SOILING) & PANEL OVERHEATING ANALYSIS
-- ----------------------------------------------------------------------------

-- 4A. Thermal Derating Curve Across Module Temperature Brackets (Site 4901)
SELECT
    CASE
        WHEN module_temp_c < 15 THEN '1. Cool (< 15C)'
        WHEN module_temp_c BETWEEN 15 AND 24.99 THEN '2. Optimal (15-25C)'
        WHEN module_temp_c BETWEEN 25 AND 34.99 THEN '3. Warm (25-35C)'
        WHEN module_temp_c BETWEEN 35 AND 44.99 THEN '4. Hot (35-45C)'
        ELSE '5. Extreme Heat (45C+)'
    END AS panel_temp_bracket,
    COUNT(*) AS daytime_readings,
    ROUND(AVG(module_temp_c), 1) AS avg_temp_c,
    ROUND(AVG(clean_ac_power_w), 2) AS avg_ac_power_kw,
    ROUND(AVG((clean_ac_power_w / clean_dc_power_w) * 100), 2) AS avg_inverter_eff_pct,
    ROUND(AVG((clean_ac_power_w / (dc_capacity_kw * clean_irradiance_wm2)) * 100 * 8.0), 2) AS normalized_pr_pct
FROM cleaned_sensor_logs
WHERE system_id = 4901
  AND clean_irradiance_wm2 > 0.5
  AND clean_dc_power_w > 10
  AND module_temp_c IS NOT NULL
GROUP BY panel_temp_bracket
ORDER BY panel_temp_bracket;

-- 4B. 14-Day Rolling Baseline & Snow/Soiling Anomaly Detection (Window Functions)
WITH daily_perf AS (
    SELECT
        measured_on::DATE AS log_date,
        COUNT(*) AS midday_readings,
        ROUND(AVG(module_temp_c), 1) AS avg_temp_c,
        ROUND(AVG((clean_ac_power_w / (dc_capacity_kw * clean_irradiance_wm2)) * 100 * 8.0), 2) AS daily_pr_pct
    FROM cleaned_sensor_logs
    WHERE system_id = 4901
      AND EXTRACT(HOUR FROM measured_on) BETWEEN 10 AND 14
      AND clean_irradiance_wm2 > 0.5
      AND clean_dc_power_w > 10
    GROUP BY measured_on::DATE
    HAVING COUNT(*) >= 30
),
rolling_soiling AS (
    SELECT
        log_date,
        avg_temp_c,
        daily_pr_pct,
        ROUND(AVG(daily_pr_pct) OVER (
            ORDER BY log_date
            ROWS BETWEEN 13 PRECEDING AND CURRENT ROW
        ), 2) AS rolling_14d_pr_pct,
        ROUND(daily_pr_pct - LAG(daily_pr_pct) OVER (ORDER BY log_date), 2) AS day_over_day_change
    FROM daily_perf
)
SELECT *
FROM rolling_soiling
WHERE ABS(day_over_day_change) >= 10
ORDER BY ABS(day_over_day_change) DESC
LIMIT 15;


-- ----------------------------------------------------------------------------
-- STEP 5: GEOSPATIAL PORTFOLIO EXPORT FOR QGIS (EPSG:4326)
-- ----------------------------------------------------------------------------
-- Export output as 'solar_sites_qgis.csv' for spatial join & Print Layout map.

SELECT
    s.system_id,
    s.system_public_name,
    s.site_location,
    s.latitude,
    s.longitude,
    s.dc_capacity_kw,
    COUNT(c.measured_on) AS total_cleaned_rows,
    ROUND(AVG(c.module_temp_c), 1) AS avg_panel_temp_c,
    ROUND(MAX(
        CASE WHEN s.system_id = 4901 THEN c.clean_ac_power_w
             ELSE c.clean_ac_power_w / 1000.0 END
    ), 2) AS peak_ac_kw,
    CASE
        WHEN s.system_id = 4901 THEN 'Full Power + Weather (83.2% Optimal PR)'
        WHEN s.system_id = 1200 THEN 'AC Meter Only (47.9 kW Clipping Ceiling)'
        WHEN s.system_id = 1220 THEN 'AC Meter Only (Winter Partial Coverage)'
        ELSE 'Weather Station Only (FL Thermal Benchmark)'
    END AS qa_audit_finding
FROM sites s
LEFT JOIN cleaned_sensor_logs c ON s.system_id = c.system_id
GROUP BY
    s.system_id,
    s.system_public_name,
    s.site_location,
    s.latitude,
    s.longitude,
    s.dc_capacity_kw
ORDER BY s.system_id;
