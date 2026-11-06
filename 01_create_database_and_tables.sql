/* =====================================================================
   01_create_database_and_tables.sql   |  SQL Server 2022 (T-SQL)
   Creates the database, three schemas and all tables.
   Run in SSMS: open file -> Execute (F5).
   ===================================================================== */
USE master;
GO
IF DB_ID(N'FreelancersDB') IS NULL
    CREATE DATABASE FreelancersDB;
GO
USE FreelancersDB;
GO

-- Schemas = logical layers --------------------------------------------
IF SCHEMA_ID(N'staging')   IS NULL EXEC('CREATE SCHEMA staging');
IF SCHEMA_ID(N'processed') IS NULL EXEC('CREATE SCHEMA processed');
IF SCHEMA_ID(N'etl')       IS NULL EXEC('CREATE SCHEMA etl');
GO

/* ---------------------------------------------------------------------
   ETL control tables
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'etl.run_log') IS NULL
CREATE TABLE etl.run_log (
    run_id        BIGINT IDENTITY(1,1) PRIMARY KEY,
    step_name     VARCHAR(30)   NOT NULL,                  -- LOAD_STAGING | TRANSFORM
    started_at    DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME(),
    finished_at   DATETIME2(0)  NULL,
    status        VARCHAR(10)   NOT NULL DEFAULT 'RUNNING'
                  CONSTRAINT ck_run_status CHECK (status IN ('RUNNING','SUCCESS','FAILED')),
    rows_read     INT           NULL,
    rows_loaded   INT           NULL,
    rows_rejected INT           NULL,
    message       NVARCHAR(2000) NULL
);
GO
IF OBJECT_ID(N'etl.dq_issue') IS NULL
CREATE TABLE etl.dq_issue (                                -- data-quality findings
    issue_id      BIGINT IDENTITY(1,1) PRIMARY KEY,
    run_id        BIGINT        NULL REFERENCES etl.run_log(run_id),
    freelancer_id VARCHAR(20)   NULL,
    column_name   VARCHAR(40)   NULL,
    raw_value     NVARCHAR(100) NULL,
    issue_type    VARCHAR(20)   NOT NULL,   -- MISSING | FORMAT_FIXED | SUSPECT_VALUE | OUT_OF_RANGE
    action_taken  VARCHAR(20)   NOT NULL,   -- SET_NULL | NORMALISED | FLAGGED
    logged_at     DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME()
);
GO

/* ---------------------------------------------------------------------
   STAGING
   landing_csv : BULK INSERT target, mirrors the CSV file exactly
   freelancers_raw : permanent raw history (adds load_id, timestamps, flag)
   Every column is text -> nothing in the file can make the load fail.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'staging.landing_csv') IS NULL
CREATE TABLE staging.landing_csv (
    freelancer_id        NVARCHAR(50)  NULL,
    name                 NVARCHAR(200) NULL,
    gender               NVARCHAR(50)  NULL,
    age                  NVARCHAR(50)  NULL,
    country              NVARCHAR(100) NULL,
    language             NVARCHAR(100) NULL,
    primary_skill        NVARCHAR(100) NULL,
    years_of_experience  NVARCHAR(50)  NULL,
    hourly_rate_usd      NVARCHAR(50)  NULL,    -- CSV header: "hourly_rate (USD)"
    rating               NVARCHAR(50)  NULL,
    is_active            NVARCHAR(50)  NULL,
    client_satisfaction  NVARCHAR(50)  NULL
);
GO
IF OBJECT_ID(N'staging.freelancers_raw') IS NULL
CREATE TABLE staging.freelancers_raw (
    stg_id               BIGINT IDENTITY(1,1) PRIMARY KEY,
    load_id              BIGINT        NOT NULL,       -- = etl.run_log.run_id of the load
    loaded_at            DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME(),
    freelancer_id        NVARCHAR(50)  NULL,
    name                 NVARCHAR(200) NULL,
    gender               NVARCHAR(50)  NULL,
    age                  NVARCHAR(50)  NULL,
    country              NVARCHAR(100) NULL,
    language             NVARCHAR(100) NULL,
    primary_skill        NVARCHAR(100) NULL,
    years_of_experience  NVARCHAR(50)  NULL,
    hourly_rate_usd      NVARCHAR(50)  NULL,
    rating               NVARCHAR(50)  NULL,
    is_active            NVARCHAR(50)  NULL,
    client_satisfaction  NVARCHAR(50)  NULL,
    processed_flag       BIT           NOT NULL DEFAULT 0
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_stg_unprocessed')
    CREATE INDEX ix_stg_unprocessed ON staging.freelancers_raw(processed_flag)
    WHERE processed_flag = 0;                          -- filtered index
GO

/* ---------------------------------------------------------------------
   PROCESSED : normalised model (1NF, 2NF, 3NF)
   language depends on country, not on the freelancer, so it lives in
   processed.country (removes the transitive dependency
   freelancer -> country -> language).
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'processed.language') IS NULL
CREATE TABLE processed.language (
    language_id    SMALLINT IDENTITY(1,1) PRIMARY KEY,
    language_name  NVARCHAR(50) NOT NULL UNIQUE
);
GO
IF OBJECT_ID(N'processed.country') IS NULL
CREATE TABLE processed.country (
    country_id     SMALLINT IDENTITY(1,1) PRIMARY KEY,
    country_name   NVARCHAR(60) NOT NULL UNIQUE,
    language_id    SMALLINT     NOT NULL REFERENCES processed.language(language_id)
);
GO
IF OBJECT_ID(N'processed.skill') IS NULL
CREATE TABLE processed.skill (
    skill_id       SMALLINT IDENTITY(1,1) PRIMARY KEY,
    skill_name     NVARCHAR(60) NOT NULL UNIQUE
);
GO
IF OBJECT_ID(N'processed.gender') IS NULL
CREATE TABLE processed.gender (
    gender_id      SMALLINT IDENTITY(1,1) PRIMARY KEY,
    gender_code    CHAR(1)      NOT NULL UNIQUE CHECK (gender_code IN ('F','M')),
    gender_name    VARCHAR(10)  NOT NULL UNIQUE
);
GO
IF NOT EXISTS (SELECT 1 FROM processed.gender)
    INSERT INTO processed.gender (gender_code, gender_name) VALUES ('F','Female'), ('M','Male');
GO
IF OBJECT_ID(N'processed.freelancer') IS NULL
CREATE TABLE processed.freelancer (
    freelancer_id        CHAR(8)       NOT NULL PRIMARY KEY
                         CONSTRAINT ck_fl_id CHECK (freelancer_id LIKE 'FL[0-9][0-9][0-9][0-9][0-9][0-9]'),
    title                VARCHAR(10)   NULL,                 -- Dr., Mr., Mrs., Ms. (split from name)
    full_name            NVARCHAR(100) NOT NULL,
    gender_id            SMALLINT      NOT NULL REFERENCES processed.gender(gender_id),
    age                  SMALLINT      NULL CONSTRAINT ck_fl_age    CHECK (age BETWEEN 16 AND 100),
    country_id           SMALLINT      NOT NULL REFERENCES processed.country(country_id),
    skill_id             SMALLINT      NOT NULL REFERENCES processed.skill(skill_id),
    years_of_experience  SMALLINT      NULL CONSTRAINT ck_fl_yoe    CHECK (years_of_experience BETWEEN 0 AND 60),
    hourly_rate_usd      DECIMAL(8,2)  NULL CONSTRAINT ck_fl_rate   CHECK (hourly_rate_usd > 0),
    rating               DECIMAL(2,1)  NULL CONSTRAINT ck_fl_rating CHECK (rating BETWEEN 0 AND 5),
    is_active            BIT           NULL,
    client_satisfaction  DECIMAL(5,2)  NULL CONSTRAINT ck_fl_csat   CHECK (client_satisfaction BETWEEN 0 AND 100),
    created_at           DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME(),
    updated_at           DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME()
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='ix_freelancer_country')
    CREATE INDEX ix_freelancer_country ON processed.freelancer(country_id);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='ix_freelancer_skill')
    CREATE INDEX ix_freelancer_skill ON processed.freelancer(skill_id);
GO
PRINT 'Step 1 done: database, schemas and tables created.';
