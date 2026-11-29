USE GlobalFreelancersDB;
GO
CREATE OR ALTER PROCEDURE etl.usp_LoadCsv
    @CsvPath NVARCHAR(4000),
    @BatchId BIGINT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @BatchId = NULL;
    IF NULLIF(LTRIM(RTRIM(@CsvPath)), N'') IS NULL THROW 51000, 'CSV path is required.', 1;
    INSERT etl.LoadBatch(source_path) VALUES (@CsvPath);
    SET @BatchId = CONVERT(BIGINT, SCOPE_IDENTITY());
    BEGIN TRY
        BEGIN TRAN;
        TRUNCATE TABLE staging.CsvLanding;
        DECLARE @Sql NVARCHAR(MAX) = N'BULK INSERT staging.CsvLanding FROM '''
          + REPLACE(@CsvPath, '''', '''''')
          + N''' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', CODEPAGE = ''65001'', ROWTERMINATOR = ''0x0a'', TABLOCK);';
        EXEC sys.sp_executesql @Sql;
        INSERT staging.FreelancersRaw (
            batch_id, freelancer_ID, [name], gender, age, country, [language], primary_skill,
            years_of_experience, hourly_rate, rating, is_active, client_satisfaction
        )
        SELECT @BatchId, freelancer_ID, [name], gender, age, country, [language], primary_skill,
            years_of_experience, hourly_rate, rating, is_active, client_satisfaction
        FROM staging.CsvLanding;
        DECLARE @Count INT = @@ROWCOUNT;
        IF @Count = 0 THROW 51001, 'No rows imported. Check the CSV path and format.', 1;
        UPDATE etl.LoadBatch SET status='LOADED', rows_loaded=@Count, finished_at=SYSUTCDATETIME()
        WHERE batch_id=@BatchId;
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        UPDATE etl.LoadBatch SET status='FAILED', finished_at=SYSUTCDATETIME(),
            error_message=ERROR_MESSAGE() WHERE batch_id=@BatchId;
        THROW;
    END CATCH
END;
GO
CREATE OR ALTER PROCEDURE etl.usp_ProcessBatch
    @BatchId BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM etl.LoadBatch WHERE batch_id=@BatchId AND status IN ('LOADED','COMPLETED'))
        THROW 51002, 'Batch does not exist or has not been loaded.', 1;
    BEGIN TRY
        BEGIN TRAN;
        DELETE FROM etl.DataQualityIssue WHERE batch_id=@BatchId;
        DROP TABLE IF EXISTS #Clean;
        ;WITH normalized AS (
            SELECT r.raw_id, r.batch_id,
                NULLIF(LTRIM(RTRIM(r.freelancer_ID)), '') AS freelancer_id,
                NULLIF(LTRIM(RTRIM(r.[name])), '') AS full_name,
                LOWER(NULLIF(LTRIM(RTRIM(r.gender)), '')) AS gender_raw,
                NULLIF(LTRIM(RTRIM(r.age)), '') AS age_raw,
                NULLIF(LTRIM(RTRIM(r.country)), '') AS country_name,
                NULLIF(LTRIM(RTRIM(r.[language])), '') AS language_name,
                NULLIF(LTRIM(RTRIM(r.primary_skill)), '') AS skill_name,
                NULLIF(LTRIM(RTRIM(r.years_of_experience)), '') AS exp_raw,
                NULLIF(LTRIM(RTRIM(r.hourly_rate)), '') AS rate_raw,
                NULLIF(LTRIM(RTRIM(r.rating)), '') AS rating_raw,
                LOWER(NULLIF(LTRIM(RTRIM(r.is_active)), '')) AS active_raw,
                NULLIF(LTRIM(RTRIM(r.client_satisfaction)), '') AS satisfaction_raw
            FROM staging.FreelancersRaw r WHERE r.batch_id=@BatchId
        ), parsed AS (
            SELECT n.*,
                CASE WHEN gender_raw IN ('f','female') THEN 'Female'
                     WHEN gender_raw IN ('m','male') THEN 'Male' ELSE NULL END AS gender_value,
                TRY_CONVERT(DECIMAL(10,2), age_raw) AS age_number,
                TRY_CONVERT(DECIMAL(10,2), exp_raw) AS exp_number,
                TRY_CONVERT(DECIMAL(10,2), REPLACE(REPLACE(REPLACE(UPPER(rate_raw),'USD',''),'$',''),' ','')) AS rate_number,
                TRY_CONVERT(DECIMAL(10,2), rating_raw) AS rating_number,
                CASE WHEN active_raw IN ('1','y','yes','true') THEN CONVERT(BIT,1)
                     WHEN active_raw IN ('0','n','no','false') THEN CONVERT(BIT,0) ELSE NULL END AS active_value,
                TRY_CONVERT(DECIMAL(10,2), REPLACE(satisfaction_raw,'%','')) AS satisfaction_number,
                ROW_NUMBER() OVER (PARTITION BY freelancer_id ORDER BY raw_id DESC) AS id_rank
            FROM normalized n
        )
        SELECT *,
            CASE WHEN age_number BETWEEN 16 AND 100 AND age_number=FLOOR(age_number) THEN CONVERT(TINYINT,age_number) END AS clean_age,
            CASE WHEN exp_number BETWEEN 0 AND 80 AND exp_number=FLOOR(exp_number) THEN CONVERT(TINYINT,exp_number) END AS clean_exp,
            CASE WHEN rate_number BETWEEN 0 AND 99999999.99 THEN rate_number END AS clean_rate,
            CASE WHEN rating_number BETWEEN 0 AND 5 THEN CONVERT(DECIMAL(3,1),rating_number) END AS clean_rating,
            CASE WHEN satisfaction_number BETWEEN 0 AND 100 THEN satisfaction_number END AS clean_satisfaction
        INTO #Clean FROM parsed;

        INSERT etl.DataQualityIssue (batch_id, raw_id, column_name, issue_type, raw_value)
        SELECT @BatchId, c.raw_id, v.column_name, v.issue_type, v.raw_value
        FROM #Clean c
        CROSS APPLY (VALUES
            ('freelancer_ID', CASE WHEN c.freelancer_id IS NULL THEN 'MISSING_REQUIRED' WHEN c.id_rank>1 THEN 'DUPLICATE_ID' END, CONVERT(NVARCHAR(300),c.freelancer_id)),
            ('name', CASE WHEN c.full_name IS NULL THEN 'MISSING_REQUIRED' END, CONVERT(NVARCHAR(300),c.full_name)),
            ('country', CASE WHEN c.country_name IS NULL THEN 'MISSING_REQUIRED' END, CONVERT(NVARCHAR(300),c.country_name)),
            ('language', CASE WHEN c.language_name IS NULL THEN 'MISSING_REQUIRED' END, CONVERT(NVARCHAR(300),c.language_name)),
            ('primary_skill', CASE WHEN c.skill_name IS NULL THEN 'MISSING_REQUIRED' END, CONVERT(NVARCHAR(300),c.skill_name)),
            ('gender', CASE WHEN c.gender_raw IS NULL THEN 'MISSING' WHEN c.gender_value IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.gender_raw)),
            ('age', CASE WHEN c.age_raw IS NULL THEN 'MISSING' WHEN c.clean_age IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.age_raw)),
            ('years_of_experience', CASE WHEN c.exp_raw IS NULL THEN 'MISSING' WHEN c.clean_exp IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.exp_raw)),
            ('hourly_rate', CASE WHEN c.rate_raw IS NULL THEN 'MISSING' WHEN c.clean_rate IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.rate_raw)),
            ('rating', CASE WHEN c.rating_raw IS NULL THEN 'MISSING' WHEN c.clean_rating IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.rating_raw)),
            ('is_active', CASE WHEN c.active_raw IS NULL THEN 'MISSING' WHEN c.active_value IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.active_raw)),
            ('client_satisfaction', CASE WHEN c.satisfaction_raw IS NULL THEN 'MISSING' WHEN c.clean_satisfaction IS NULL THEN 'INVALID_VALUE' END, CONVERT(NVARCHAR(300),c.satisfaction_raw))
        ) v(column_name, issue_type, raw_value)
        WHERE v.issue_type IS NOT NULL;

        IF NOT EXISTS (SELECT 1 FROM #Clean WHERE freelancer_id IS NOT NULL AND full_name IS NOT NULL
             AND country_name IS NOT NULL AND language_name IS NOT NULL AND skill_name IS NOT NULL AND id_rank=1)
            THROW 51003, 'No valid freelancer records in this batch.', 1;

        DELETE FROM processed.Freelancer;
        DELETE FROM processed.Country;
        DELETE FROM processed.[Language];
        DELETE FROM processed.Skill;
        INSERT processed.Country(country_name)
            SELECT DISTINCT country_name FROM #Clean WHERE country_name IS NOT NULL;
        INSERT processed.[Language](language_name)
            SELECT DISTINCT language_name FROM #Clean WHERE language_name IS NOT NULL;
        INSERT processed.Skill(skill_name)
            SELECT DISTINCT skill_name FROM #Clean WHERE skill_name IS NOT NULL;
        INSERT processed.Freelancer (
            freelancer_id, full_name, gender, age, country_id, language_id, primary_skill_id,
            years_of_experience, hourly_rate_usd, rating, is_active, client_satisfaction_pct, batch_id
        )
        SELECT c.freelancer_id, c.full_name, c.gender_value, c.clean_age,
            co.country_id, la.language_id, sk.skill_id, c.clean_exp, c.clean_rate,
            c.clean_rating, c.active_value, c.clean_satisfaction, @BatchId
        FROM #Clean c
        JOIN processed.Country co ON c.country_name=co.country_name
        JOIN processed.[Language] la ON c.language_name=la.language_name
        JOIN processed.Skill sk ON c.skill_name=sk.skill_name
        WHERE c.freelancer_id IS NOT NULL AND c.full_name IS NOT NULL AND c.id_rank=1;
        DECLARE @ProcessedCount INT = @@ROWCOUNT;
        UPDATE etl.LoadBatch SET status='COMPLETED', rows_processed=@ProcessedCount,
            finished_at=SYSUTCDATETIME(), error_message=NULL WHERE batch_id=@BatchId;
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        UPDATE etl.LoadBatch SET status='FAILED', finished_at=SYSUTCDATETIME(),
            error_message=ERROR_MESSAGE() WHERE batch_id=@BatchId;
        THROW;
    END CATCH
END;
GO
CREATE OR ALTER PROCEDURE etl.usp_RunPipeline
    @CsvPath NVARCHAR(4000)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @BatchId BIGINT;
    EXEC etl.usp_LoadCsv @CsvPath=@CsvPath, @BatchId=@BatchId OUTPUT;
    EXEC etl.usp_ProcessBatch @BatchId=@BatchId;
    SELECT batch_id, status, rows_loaded, rows_processed, started_at, finished_at, error_message
    FROM etl.LoadBatch WHERE batch_id=@BatchId;
END;
GO
