USE master;
GO
IF DB_ID(N'GlobalFreelancersDB') IS NULL
    CREATE DATABASE GlobalFreelancersDB;
GO
USE GlobalFreelancersDB;
GO
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'staging') EXEC('CREATE SCHEMA staging');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'processed') EXEC('CREATE SCHEMA processed');
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'etl') EXEC('CREATE SCHEMA etl');
GO
IF OBJECT_ID('etl.LoadBatch', 'U') IS NULL
CREATE TABLE etl.LoadBatch (
    batch_id BIGINT IDENTITY(1,1) PRIMARY KEY,
    source_path NVARCHAR(4000) NOT NULL,
    started_at DATETIME2(0) NOT NULL DEFAULT SYSUTCDATETIME(),
    finished_at DATETIME2(0) NULL,
    status VARCHAR(15) NOT NULL DEFAULT 'RUNNING',
    rows_loaded INT NULL,
    rows_processed INT NULL,
    error_message NVARCHAR(4000) NULL,
    CONSTRAINT CK_LoadBatch_Status CHECK (status IN ('RUNNING','LOADED','COMPLETED','FAILED'))
);
GO
IF OBJECT_ID('staging.CsvLanding', 'U') IS NULL
CREATE TABLE staging.CsvLanding (
    freelancer_ID NVARCHAR(100) NULL,
    [name] NVARCHAR(300) NULL,
    gender NVARCHAR(100) NULL,
    age NVARCHAR(100) NULL,
    country NVARCHAR(200) NULL,
    [language] NVARCHAR(200) NULL,
    primary_skill NVARCHAR(200) NULL,
    years_of_experience NVARCHAR(100) NULL,
    hourly_rate NVARCHAR(100) NULL,
    rating NVARCHAR(100) NULL,
    is_active NVARCHAR(100) NULL,
    client_satisfaction NVARCHAR(100) NULL
);
GO
IF OBJECT_ID('staging.FreelancersRaw', 'U') IS NULL
CREATE TABLE staging.FreelancersRaw (
    raw_id BIGINT IDENTITY(1,1) PRIMARY KEY,
    batch_id BIGINT NOT NULL REFERENCES etl.LoadBatch(batch_id),
    freelancer_ID NVARCHAR(100) NULL,
    [name] NVARCHAR(300) NULL,
    gender NVARCHAR(100) NULL,
    age NVARCHAR(100) NULL,
    country NVARCHAR(200) NULL,
    [language] NVARCHAR(200) NULL,
    primary_skill NVARCHAR(200) NULL,
    years_of_experience NVARCHAR(100) NULL,
    hourly_rate NVARCHAR(100) NULL,
    rating NVARCHAR(100) NULL,
    is_active NVARCHAR(100) NULL,
    client_satisfaction NVARCHAR(100) NULL,
    loaded_at DATETIME2(0) NOT NULL DEFAULT SYSUTCDATETIME()
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_FreelancersRaw_Batch' AND object_id=OBJECT_ID('staging.FreelancersRaw'))
CREATE INDEX IX_FreelancersRaw_Batch ON staging.FreelancersRaw(batch_id, raw_id);
GO
IF OBJECT_ID('etl.DataQualityIssue','U') IS NULL
CREATE TABLE etl.DataQualityIssue (
    issue_id BIGINT IDENTITY(1,1) PRIMARY KEY,
    batch_id BIGINT NOT NULL REFERENCES etl.LoadBatch(batch_id),
    raw_id BIGINT NOT NULL REFERENCES staging.FreelancersRaw(raw_id),
    column_name SYSNAME NOT NULL,
    issue_type VARCHAR(40) NOT NULL,
    raw_value NVARCHAR(300) NULL,
    created_at DATETIME2(0) NOT NULL DEFAULT SYSUTCDATETIME()
);
GO
IF OBJECT_ID('processed.Country','U') IS NULL
CREATE TABLE processed.Country (
    country_id INT IDENTITY(1,1) PRIMARY KEY,
    country_name NVARCHAR(200) NOT NULL UNIQUE
);
GO
IF OBJECT_ID('processed.Language','U') IS NULL
CREATE TABLE processed.[Language] (
    language_id INT IDENTITY(1,1) PRIMARY KEY,
    language_name NVARCHAR(200) NOT NULL UNIQUE
);
GO
IF OBJECT_ID('processed.Skill','U') IS NULL
CREATE TABLE processed.Skill (
    skill_id INT IDENTITY(1,1) PRIMARY KEY,
    skill_name NVARCHAR(200) NOT NULL UNIQUE
);
GO
IF OBJECT_ID('processed.Freelancer','U') IS NULL
CREATE TABLE processed.Freelancer (
    freelancer_id NVARCHAR(100) NOT NULL PRIMARY KEY,
    full_name NVARCHAR(300) NOT NULL,
    gender VARCHAR(10) NULL,
    age TINYINT NULL,
    country_id INT NOT NULL REFERENCES processed.Country(country_id),
    language_id INT NOT NULL REFERENCES processed.[Language](language_id),
    primary_skill_id INT NOT NULL REFERENCES processed.Skill(skill_id),
    years_of_experience TINYINT NULL,
    hourly_rate_usd DECIMAL(10,2) NULL,
    rating DECIMAL(3,1) NULL,
    is_active BIT NULL,
    client_satisfaction_pct DECIMAL(5,2) NULL,
    batch_id BIGINT NOT NULL REFERENCES etl.LoadBatch(batch_id),
    CONSTRAINT CK_Freelancer_Gender CHECK (gender IN ('Female','Male') OR gender IS NULL),
    CONSTRAINT CK_Freelancer_Age CHECK (age BETWEEN 16 AND 100 OR age IS NULL),
    CONSTRAINT CK_Freelancer_Experience CHECK (years_of_experience BETWEEN 0 AND 80 OR years_of_experience IS NULL),
    CONSTRAINT CK_Freelancer_Rate CHECK (hourly_rate_usd >= 0 OR hourly_rate_usd IS NULL),
    CONSTRAINT CK_Freelancer_Rating CHECK (rating BETWEEN 0 AND 5 OR rating IS NULL),
    CONSTRAINT CK_Freelancer_Satisfaction CHECK (client_satisfaction_pct BETWEEN 0 AND 100 OR client_satisfaction_pct IS NULL)
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Freelancer_Country' AND object_id=OBJECT_ID('processed.Freelancer'))
CREATE INDEX IX_Freelancer_Country ON processed.Freelancer(country_id);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Freelancer_Skill' AND object_id=OBJECT_ID('processed.Freelancer'))
CREATE INDEX IX_Freelancer_Skill ON processed.Freelancer(primary_skill_id);
GO
