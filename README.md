# Solar PV Portfolio Telemetry Audit, Efficiency Modeling & Geospatial Mapping

An end-to-end data engineering, SQL analytics, and GIS cartography project auditing **660,496** 1-minute solar telemetry records from the **NREL PVDAQ** open dataset across four East Coast commercial installations in Maryland, New York, and Florida.

---

## Project Overview & Tech Stack

* **Data Ingestion & Normalization:** PowerShell (schema unification across heterogeneous daily CSV exports)
* **Relational Database & Analytics:** PostgreSQL 18 (Views, Common Table Expressions, Window Functions, `LAG()`, 14-Day Rolling Averages)
* **Geospatial Analysis & Cartography:** QGIS (`EPSG:4326 - WGS 84`, Spatial Joins, Print Layout at 300 DPI)

---

## Portfolio Installations Audited (2015 Telemetry)

| System ID | Site Name | Location | DC Capacity | Cleaned Records | Primary Telemetry & Engineering Finding |
| :--- | :--- | :--- | :---: | :---: | :--- |
| **4901** | NIST Canopy 1 | Gaithersburg, MD | 243.00 kW | 523,797 | Full AC/DC/Irradiance/Temp; **83.17% optimal PR**; uncalibrated pyranometer mV channel |
| **1200** | BWI Hilton | Linthicum, MD | — | 27,728 | AC Meter Only; flat **~47.9 kW inverter clipping ceiling** across Spring/Summer/Fall |
| **1220** | Port Chester | Port Chester, NY | — | 5,905 | AC Meter Only; winter-only partial telemetry coverage (`1.64 kW` midday avg) |
| **1303** | Cocoa Benchmark | Cocoa, FL | — | 103,066 | Weather Station Only; southern thermal & irradiance benchmark |

---

## Five-Stage Pipeline Architecture

### Step 1: Ingestion & Schema Verification
* Consolidated raw daily sensor logs into normalized PostgreSQL tables (`sites` and `sensor_logs`), indexing by `system_id` and `measured_on` timestamp.

### Step 2: Sensor QA/QC Audit (`cleaned_sensor_logs` View)
* Built a reusable SQL view (`cleaned_sensor_logs`) to sanitize night-time negative-power meter drift (`< 0` clamped to `0`) and filter physically implausible irradiance spikes (`> 1,500`).
* Identified mixed unit scales across sites: **Watts** on Sites `1200` and `1220` vs. **kilowatts (kW)** and an **uncalibrated millivolt (mV) pyranometer channel** (`max 12.11 mV`) on Site `4901`.

### Step 3: Panel Efficiency, Inverter Conversion & Clipping
* **Inverter Conversion Curve (Site 4901):** Modeled monthly AC/DC conversion efficiency rising from **81.45%** in winter (`14.8°C` avg panel temp) to **86.03%** in peak summer (`37.7°C`, `133.63 kW` midday average, `260.00 kW` peak).
* **Inverter Clipping Detection (Site 1200):** Cross-site seasonal queries revealed a flat peak AC ceiling at **47.72–47.92 kW** across Spring, Summer, and Fall, diagnosing inverter saturation.

### Step 4: Thermal Derating & Soiling Detection (Window Functions)
* **Panel Overheating Curve:** Grouped 190,517 active daytime readings into five module temperature brackets, proving Performance Ratio peaks at **83.17%** (`15–25°C`, avg `20.3°C`) and drops **-5.64 percentage points** to **77.53%** under extreme heat (`45°C+`, avg `50.1°C`).
* **Snow Cover & Pollen/Rain-Wash Events:** Applied a **14-day rolling average** (`AVG(...) OVER (ROWS BETWEEN 13 PRECEDING AND CURRENT ROW)`) and `LAG()` delta analysis to separate cloud noise from physical events:
  * **Winter Snow Coverage (Jan–Feb 2015, `-6.8°C`):** Daily PR crashed to **4.53%** (`-97.29 pt` drop) before rebounding **+52.68 pts** upon above-freezing thaw (`13.1°C`).
  * **Spring Pollen & Rain Wash (May 2015, `20.5°C`):** Isolated a `-46.28 pt` accumulation dip followed by a `+42.09 pt` rain-wash recovery while the 14-day baseline held steady at `~82.9%`.

### Step 5: Geospatial Portfolio Mapping (QGIS)
* Exported site-level KPIs and QA/QC audit classifications (`solar_sites_qgis.csv`) from PostgreSQL.
* Executed a one-to-one spatial join (`intersects` predicate in `EPSG:4326`) against North American boundary polygons in QGIS and exported a 300 DPI cartographic layout (`solar_portfolio_map.png`).

---

## Repository Structure

```text
├── solar_pv_telemetry_portfolio_pipeline.sql   # Complete 5-step PostgreSQL 18 analytics & export script
├── solar_portfolio_map.png                     # 300 DPI QGIS Print Layout map (EPSG:4326)
└── README.md                                   # Project documentation & engineering findings
```

## Data Attribution
* Telemetry data sourced from the **National Renewable Energy Laboratory (NREL) PVDAQ** open data archive.
