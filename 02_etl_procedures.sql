/* =====================================================================
   02_etl_procedures.sql
     etl.sp_load_staging   @csv_path : CSV file -> staging.freelancers_raw
     etl.sp_transform                : staging -> processed (clean + normalise)
     etl.sp_run_pipeline   @csv_path : both, in order (what the Agent job calls)
   ===================================================================== */
USE FreelancersDB;
GO

/* ---------------------------------------------------------------------
   1) EXTRACT + LOAD
   BULK INSERT needs the file path as a literal, so dynamic SQL is used.
   The path is on the SERVER (the machine running SQL Server) and the
   SQL Server service account must be able to read it.
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE etl.sp_load_staging
    @csv_path NVARCHAR(260) = N'C:\ETL\global_freelancers_raw.csv'
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @run BIGINT, @rows INT, @sql NVARCHAR(MAX);

    INSERT INTO etl.run_log(step_name) VALUES ('LOAD_STAGING');
    SET @run = SCOPE_IDENTITY();

    BEGIN TRY
        TRUNCATE TABLE staging.landing_csv;

        SET @sql = N'BULK INSERT staging.landing_csv FROM ' + QUOTENAME(@csv_path, '''') + N'
                     WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDTERMINATOR = '','',
                           ROWTERMINATOR = ''0x0a'', CODEPAGE = ''65001'', TABLOCK);';
        EXEC sys.sp_executesql @sql;

        INSERT INTO staging.freelancers_raw
              (load_id, freelancer_id, name, gender, age, country, language, primary_skill,
               years_of_experience, hourly_rate_usd, rating, is_active, client_satisfaction)
        SELECT @run, freelancer_id, name, gender, age, country, language, primary_skill,
               years_of_experience, hourly_rate_usd, rating, is_active,
               REPLACE(client_satisfaction, CHAR(13), '')   -- last column: drop CR if file has CRLF
        FROM staging.landing_csv;
        SET @rows = @@ROWCOUNT;

        UPDATE etl.run_log
           SET status = 'SUCCESS', finished_at = SYSDATETIME(), rows_read = @rows, rows_loaded = @rows
         WHERE run_id = @run;
    END TRY
    BEGIN CATCH
        UPDATE etl.run_log
           SET status = 'FAILED', finished_at = SYSDATETIME(), message = LEFT(ERROR_MESSAGE(), 2000)
         WHERE run_id = @run;
        THROW;                                           -- make the Agent step fail too
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   2) TRANSFORM
   - only rows with processed_flag = 0 are handled
   - newest load wins if the same freelancer_id appears twice
   - one transaction: either everything is applied or nothing
   - safe to run again (UPDATE existing, INSERT new)
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE etl.sp_transform
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @run BIGINT, @read INT, @loaded INT;

    INSERT INTO etl.run_log(step_name) VALUES ('TRANSFORM');
    SET @run = SCOPE_IDENTITY();

    BEGIN TRY
        SELECT @read = COUNT(*) FROM staging.freelancers_raw WHERE processed_flag = 0;

        BEGIN TRAN;

        /* 2a) CLEAN into a temp table --------------------------------- */
        IF OBJECT_ID('tempdb..#clean') IS NOT NULL DROP TABLE #clean;

        ;WITH latest AS (                                -- de-duplicate on business key
            SELECT *, ROW_NUMBER() OVER (PARTITION BY UPPER(TRIM(freelancer_id))
                                         ORDER BY load_id DESC, stg_id DESC) AS rn
            FROM staging.freelancers_raw
            WHERE processed_flag = 0
        ),
        parsed AS (
            SELECT
                UPPER(TRIM(freelancer_id))                                        AS freelancer_id,
                CASE WHEN TRIM(name) LIKE 'Dr.%'   THEN 'Dr.'
                     WHEN TRIM(name) LIKE 'Mrs.%'  THEN 'Mrs.'
                     WHEN TRIM(name) LIKE 'Mr.%'   THEN 'Mr.'
                     WHEN TRIM(name) LIKE 'Ms.%'   THEN 'Ms.'
                     WHEN TRIM(name) LIKE 'Miss.%' THEN 'Miss.' END               AS title,
                TRIM(CASE WHEN TRIM(name) LIKE 'Dr.%'   THEN SUBSTRING(TRIM(name), 4, 200)
                          WHEN TRIM(name) LIKE 'Mrs.%'  THEN SUBSTRING(TRIM(name), 5, 200)
                          WHEN TRIM(name) LIKE 'Mr.%'   THEN SUBSTRING(TRIM(name), 4, 200)
                          WHEN TRIM(name) LIKE 'Ms.%'   THEN SUBSTRING(TRIM(name), 4, 200)
                          WHEN TRIM(name) LIKE 'Miss.%' THEN SUBSTRING(TRIM(name), 6, 200)
                          ELSE TRIM(name) END)                                    AS full_name,
                CASE UPPER(LEFT(TRIM(gender), 1)) WHEN 'F' THEN 'F' WHEN 'M' THEN 'M' END AS gender_code,
                TRY_CAST(TRY_CAST(NULLIF(TRIM(age), '') AS DECIMAL(6,1)) AS INT)  AS age,   -- '52.0' -> 52
                TRIM(country)                                                     AS country,
                TRIM(language)                                                    AS language,
                TRIM(primary_skill)                                               AS skill,
                TRY_CAST(TRY_CAST(NULLIF(TRIM(years_of_experience), '') AS DECIMAL(6,1)) AS INT) AS yoe,
                -- '$40' / 'USD 40' / '40'  ->  40.00
                TRY_CAST(NULLIF(REPLACE(REPLACE(REPLACE(UPPER(TRIM(hourly_rate_usd)), 'USD', ''), '$', ''), ' ', ''), '') AS DECIMAL(8,2)) AS hourly_rate,
                TRY_CAST(NULLIF(TRIM(rating), '') AS DECIMAL(2,1))                AS rating,
                CASE LOWER(TRIM(is_active))
                     WHEN '1' THEN 1 WHEN 'y' THEN 1 WHEN 'yes' THEN 1 WHEN 'true'  THEN 1
                     WHEN '0' THEN 0 WHEN 'n' THEN 0 WHEN 'no'  THEN 0 WHEN 'false' THEN 0 END AS is_active,
                -- '84%' -> 84.00
                TRY_CAST(NULLIF(REPLACE(TRIM(client_satisfaction), '%', ''), '') AS DECIMAL(5,2)) AS csat,
                NULLIF(TRIM(hourly_rate_usd), '')      AS raw_rate,
                NULLIF(TRIM(is_active), '')            AS raw_active,
                NULLIF(TRIM(gender), '')               AS raw_gender,
                NULLIF(TRIM(client_satisfaction), '')  AS raw_csat
            FROM latest
            WHERE rn = 1
        )
        SELECT * INTO #clean
        FROM parsed
        WHERE freelancer_id LIKE 'FL[0-9][0-9][0-9][0-9][0-9][0-9]'   -- reject malformed keys
          AND full_name <> ''
          AND gender_code IS NOT NULL AND country <> '' AND skill <> '' AND language <> '';

        /* 2b) DATA-QUALITY LOG ---------------------------------------- */
        INSERT INTO etl.dq_issue(run_id, freelancer_id, column_name, raw_value, issue_type, action_taken)
                  SELECT @run, freelancer_id, 'gender', raw_gender, 'FORMAT_FIXED', 'NORMALISED'
                    FROM #clean WHERE raw_gender COLLATE Latin1_General_CS_AS NOT IN ('F','M')   -- case-SENSITIVE: 'f' and 'm' are also fixes
        UNION ALL SELECT @run, freelancer_id, 'hourly_rate', raw_rate, 'FORMAT_FIXED', 'NORMALISED'
                    FROM #clean WHERE raw_rate LIKE '%[^0-9.]%'
        UNION ALL SELECT @run, freelancer_id, 'hourly_rate', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE hourly_rate IS NULL
        UNION ALL SELECT @run, freelancer_id, 'is_active', raw_active, 'FORMAT_FIXED', 'NORMALISED'
                    FROM #clean WHERE raw_active IS NOT NULL AND raw_active NOT IN ('0','1')
        UNION ALL SELECT @run, freelancer_id, 'is_active', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE is_active IS NULL
        UNION ALL SELECT @run, freelancer_id, 'client_satisfaction', raw_csat, 'FORMAT_FIXED', 'NORMALISED'
                    FROM #clean WHERE raw_csat LIKE '%[%]%'
        UNION ALL SELECT @run, freelancer_id, 'client_satisfaction', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE csat IS NULL
        UNION ALL SELECT @run, freelancer_id, 'rating', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE rating IS NULL
        UNION ALL SELECT @run, freelancer_id, 'rating', '0.0', 'SUSPECT_VALUE', 'FLAGGED'
                    FROM #clean WHERE rating = 0                    -- 0.0 may mean "not rated yet"
        UNION ALL SELECT @run, freelancer_id, 'age', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE age IS NULL
        UNION ALL SELECT @run, freelancer_id, 'years_of_experience', NULL, 'MISSING', 'SET_NULL'
                    FROM #clean WHERE yoe IS NULL
        UNION ALL SELECT @run, freelancer_id, 'years_of_experience', CAST(yoe AS NVARCHAR(10)), 'OUT_OF_RANGE', 'FLAGGED'
                    FROM #clean WHERE age IS NOT NULL AND yoe IS NOT NULL AND yoe > age - 16;

        /* 2c) DIMENSIONS (insert only values we do not have yet) ------- */
        INSERT INTO processed.language(language_name)
        SELECT DISTINCT c.language FROM #clean c
        WHERE NOT EXISTS (SELECT 1 FROM processed.language l WHERE l.language_name = c.language);

        INSERT INTO processed.country(country_name, language_id)
        SELECT c.country, MIN(l.language_id)
        FROM #clean c JOIN processed.language l ON l.language_name = c.language
        WHERE NOT EXISTS (SELECT 1 FROM processed.country x WHERE x.country_name = c.country)
        GROUP BY c.country;

        INSERT INTO processed.skill(skill_name)
        SELECT DISTINCT c.skill FROM #clean c
        WHERE NOT EXISTS (SELECT 1 FROM processed.skill s WHERE s.skill_name = c.skill);

        /* 2d) FACT TABLE: update existing, insert new ------------------ */
        UPDATE f
           SET title = c.title, full_name = c.full_name, gender_id = g.gender_id, age = c.age,
               country_id = co.country_id, skill_id = s.skill_id, years_of_experience = c.yoe,
               hourly_rate_usd = c.hourly_rate, rating = c.rating, is_active = c.is_active,
               client_satisfaction = c.csat, updated_at = SYSDATETIME()
        FROM processed.freelancer f
        JOIN #clean c             ON c.freelancer_id = f.freelancer_id
        JOIN processed.gender g   ON g.gender_code = c.gender_code
        JOIN processed.country co ON co.country_name = c.country
        JOIN processed.skill s    ON s.skill_name = c.skill;
        SET @loaded = @@ROWCOUNT;

        INSERT INTO processed.freelancer
              (freelancer_id, title, full_name, gender_id, age, country_id, skill_id,
               years_of_experience, hourly_rate_usd, rating, is_active, client_satisfaction)
        SELECT c.freelancer_id, c.title, c.full_name, g.gender_id, c.age, co.country_id, s.skill_id,
               c.yoe, c.hourly_rate, c.rating, c.is_active, c.csat
        FROM #clean c
        JOIN processed.gender g   ON g.gender_code = c.gender_code
        JOIN processed.country co ON co.country_name = c.country
        JOIN processed.skill s    ON s.skill_name = c.skill
        WHERE NOT EXISTS (SELECT 1 FROM processed.freelancer f WHERE f.freelancer_id = c.freelancer_id);
        SET @loaded = @loaded + @@ROWCOUNT;

        UPDATE staging.freelancers_raw SET processed_flag = 1 WHERE processed_flag = 0;

        COMMIT;

        UPDATE etl.run_log
           SET status = 'SUCCESS', finished_at = SYSDATETIME(),
               rows_read = @read, rows_loaded = @loaded, rows_rejected = @read - @loaded
         WHERE run_id = @run;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        UPDATE etl.run_log
           SET status = 'FAILED', finished_at = SYSDATETIME(), message = LEFT(ERROR_MESSAGE(), 2000)
         WHERE run_id = @run;
        THROW;
    END CATCH
END;
GO

/* ---------------------------------------------------------------------
   3) Orchestrator: load first, then transform
   --------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE etl.sp_run_pipeline
    @csv_path NVARCHAR(260) = N'C:\ETL\global_freelancers_raw.csv'
AS
BEGIN
    SET NOCOUNT ON;
    EXEC etl.sp_load_staging @csv_path = @csv_path;
    EXEC etl.sp_transform;
END;
GO
PRINT 'Step 2 done: ETL stored procedures created.';
