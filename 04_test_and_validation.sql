/* =====================================================================
   04_test_and_validation.sql
   Run the sections one at a time (select the lines, press F5).
   Expected results are written in the comments, for the provided CSV
   (1000 rows).
   ===================================================================== */
USE FreelancersDB;
GO

/* ---------- TEST 0: run the whole pipeline manually --------------------- */
EXEC etl.sp_run_pipeline @csv_path = N'C:\ETL\global_freelancers_raw.csv';
GO

/* ---------- TEST 1: row counts --------------------------------------------- */
SELECT 'staging.landing_csv'   AS tbl, COUNT(*) AS n FROM staging.landing_csv      -- 1000
UNION ALL SELECT 'staging.freelancers_raw',           COUNT(*) FROM staging.freelancers_raw   -- 1000 (2000 after a 2nd run)
UNION ALL SELECT 'processed.freelancer',              COUNT(*) FROM processed.freelancer      -- 1000 (also after a 2nd run)
UNION ALL SELECT 'processed.country',                 COUNT(*) FROM processed.country         -- 21
UNION ALL SELECT 'processed.language',                COUNT(*) FROM processed.language        -- 16
UNION ALL SELECT 'processed.skill',                   COUNT(*) FROM processed.skill           -- 10
UNION ALL SELECT 'processed.gender',                  COUNT(*) FROM processed.gender;         -- 2
GO

/* ---------- TEST 2: logs --------------------------------------------------- */
SELECT * FROM etl.run_log ORDER BY run_id;                 -- every status = SUCCESS
SELECT issue_type, column_name, COUNT(*) AS n
FROM etl.dq_issue GROUP BY issue_type, column_name ORDER BY n DESC;
-- Expected for ONE run (CSV provided): gender FORMAT_FIXED 804, client_satisfaction FORMAT_FIXED 710,
-- is_active FORMAT_FIXED 539, hourly_rate FORMAT_FIXED 441, client_satisfaction MISSING 176,
-- rating SUSPECT_VALUE 145, rating MISSING 101, hourly_rate MISSING 94, is_active MISSING 89,
-- years_of_experience MISSING 51, age MISSING 30
GO

/* ---------- TEST 3: cleaning really happened (RAW vs CLEAN) ----------------- */
SELECT COUNT(DISTINCT gender)          AS raw_gender_variants,   -- 10
       COUNT(DISTINCT hourly_rate_usd) AS raw_rate_variants,     -- 18 (+ NULL not counted)
       COUNT(DISTINCT is_active)       AS raw_active_variants    -- 8
FROM staging.freelancers_raw;

SELECT COUNT(DISTINCT gender_id)       AS clean_gender_values,  -- 2
       COUNT(DISTINCT hourly_rate_usd) AS clean_rate_values     -- 6  (20,30,40,50,75,100)
FROM processed.freelancer;

SELECT is_active, COUNT(*) AS n FROM processed.freelancer GROUP BY is_active;   -- only 1, 0, NULL

-- side-by-side proof for a few rows
SELECT TOP 10 r.freelancer_id, r.name, f.title, f.full_name,
       r.gender, g.gender_name, r.hourly_rate_usd AS raw_rate, f.hourly_rate_usd,
       r.is_active AS raw_active, f.is_active, r.client_satisfaction AS raw_csat, f.client_satisfaction
FROM staging.freelancers_raw r
JOIN processed.freelancer f ON f.freelancer_id = r.freelancer_id
JOIN processed.gender g     ON g.gender_id = f.gender_id
ORDER BY r.freelancer_id;
GO

/* ---------- TEST 4: normalisation / integrity -------------------------------- */
-- 4a) no orphan foreign keys (expected 0)
SELECT COUNT(*) AS orphans
FROM processed.freelancer f
LEFT JOIN processed.country c ON c.country_id = f.country_id
LEFT JOIN processed.skill   s ON s.skill_id   = f.skill_id
LEFT JOIN processed.gender  g ON g.gender_id  = f.gender_id
WHERE c.country_id IS NULL OR s.skill_id IS NULL OR g.gender_id IS NULL;

-- 4b) 3NF proof: each country has exactly ONE language (expected 0 rows)
SELECT country_name, COUNT(*) FROM processed.country GROUP BY country_name HAVING COUNT(*) > 1;

-- 4c) constraints reject bad data: this statement MUST FAIL (rating 9.9 > 5). Take a screenshot of the error.
INSERT INTO processed.freelancer (freelancer_id, full_name, gender_id, country_id, skill_id, rating)
VALUES ('FL999999', 'Test User', 1, 1, 1, 9.9);
GO

/* ---------- TEST 5: idempotency (run the pipeline AGAIN) --------------------- */
EXEC etl.sp_run_pipeline @csv_path = N'C:\ETL\global_freelancers_raw.csv';
SELECT COUNT(*) AS processed_rows FROM processed.freelancer;                  -- still 1000
SELECT COUNT(*) AS staging_rows   FROM staging.freelancers_raw;               -- 2000
SELECT COUNT(*) AS unprocessed    FROM staging.freelancers_raw WHERE processed_flag = 0;  -- 0
GO

/* ---------- TEST 6: error handling ------------------------------------------- */
-- A wrong path must produce a FAILED row in the log and leave processed data untouched.
BEGIN TRY
    EXEC etl.sp_load_staging @csv_path = N'C:\ETL\does_not_exist.csv';
END TRY
BEGIN CATCH
    PRINT 'Expected error: ' + ERROR_MESSAGE();
END CATCH;
SELECT TOP 1 * FROM etl.run_log ORDER BY run_id DESC;                         -- status FAILED + message
GO

/* ---------- TEST 7: the SQL Server Agent job ---------------------------------- */
-- 7a) the job and its 02:00 schedule exist
SELECT j.name, j.enabled, s.name AS schedule_name, s.freq_type AS [4=daily],
       s.active_start_time AS [20000=02:00:00]
FROM msdb.dbo.sysjobs j
JOIN msdb.dbo.sysjobschedules js ON js.job_id = j.job_id
JOIN msdb.dbo.sysschedules s     ON s.schedule_id = js.schedule_id
WHERE j.name = N'FreelancersDB_Daily_ETL';

-- 7b) start it NOW, wait ~10 seconds, then read the history
EXEC msdb.dbo.sp_start_job @job_name = N'FreelancersDB_Daily_ETL';
WAITFOR DELAY '00:00:10';
SELECT TOP 5 h.step_id, h.step_name, h.run_status AS [1=OK], h.run_date, h.run_time, h.message
FROM msdb.dbo.sysjobhistory h JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
WHERE j.name = N'FreelancersDB_Daily_ETL' ORDER BY h.instance_id DESC;
SELECT TOP 4 * FROM etl.run_log ORDER BY run_id DESC;    -- new LOAD_STAGING + TRANSFORM rows

-- 7c) optional: prove the 02:00 trigger itself. Temporarily set the schedule 2 minutes ahead:
--   EXEC msdb.dbo.sp_update_schedule @name = N'Every day at 02:00', @active_start_time = 143000; -- e.g. 14:30:00
--   ...wait, check history...  then restore it:
--   EXEC msdb.dbo.sp_update_schedule @name = N'Every day at 02:00', @active_start_time = 020000;
GO

/* ---------- Example analytics on the clean model ------------------------------ */
SELECT co.country_name, l.language_name, COUNT(*) AS freelancers,
       ROUND(AVG(f.hourly_rate_usd), 2) AS avg_rate, ROUND(AVG(f.rating), 2) AS avg_rating
FROM processed.freelancer f
JOIN processed.country  co ON co.country_id  = f.country_id
JOIN processed.language l  ON l.language_id  = co.language_id
GROUP BY co.country_name, l.language_name
ORDER BY freelancers DESC;

SELECT s.skill_name, ROUND(AVG(f.hourly_rate_usd), 2) AS avg_rate, COUNT(*) AS n
FROM processed.freelancer f JOIN processed.skill s ON s.skill_id = f.skill_id
GROUP BY s.skill_name ORDER BY avg_rate DESC;
GO
