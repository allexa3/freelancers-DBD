/* =====================================================================
   03_create_agent_job.sql  |  SQL Server Agent automation
   One job "FreelancersDB_Daily_ETL", 2 steps, scheduled every day 02:00:
       Step 1  Load CSV into staging        (on success -> step 2, on failure -> quit with failure)
       Step 2  Transform staging -> processed
   Prerequisite: SQL Server Agent service must be RUNNING
   (SSMS Object Explorer: "SQL Server Agent" must not show a red/stopped icon).
   NOTE: SQL Server Agent is NOT available in the Express edition.
   ===================================================================== */
USE msdb;
GO

-- Remove an older version of the job so the script can be re-run ----------
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'FreelancersDB_Daily_ETL')
    EXEC msdb.dbo.sp_delete_job @job_name = N'FreelancersDB_Daily_ETL', @delete_unused_schedule = 1;
GO

-- 1) the job ------------------------------------------------------------------
EXEC msdb.dbo.sp_add_job
     @job_name    = N'FreelancersDB_Daily_ETL',
     @enabled     = 1,
     @description = N'Daily 02:00: load freelancers CSV into staging, then clean and normalise into processed schema.';

-- 2) step 1: load -----------------------------------------------------------------
EXEC msdb.dbo.sp_add_jobstep
     @job_name          = N'FreelancersDB_Daily_ETL',
     @step_id           = 1,
     @step_name         = N'1 - Load CSV into staging',
     @subsystem         = N'TSQL',
     @database_name     = N'FreelancersDB',
     @command           = N'EXEC etl.sp_load_staging @csv_path = N''C:\ETL\global_freelancers_raw.csv'';',
     @on_success_action = 3,      -- 3 = go to next step
     @on_fail_action    = 2,      -- 2 = quit the job reporting failure
     @retry_attempts    = 2,      -- retry twice (e.g. file still being copied)
     @retry_interval    = 5;      -- minutes between retries

-- 3) step 2: transform -------------------------------------------------------------
EXEC msdb.dbo.sp_add_jobstep
     @job_name          = N'FreelancersDB_Daily_ETL',
     @step_id           = 2,
     @step_name         = N'2 - Transform staging to processed',
     @subsystem         = N'TSQL',
     @database_name     = N'FreelancersDB',
     @command           = N'EXEC etl.sp_transform;',
     @on_success_action = 1,      -- 1 = quit reporting success
     @on_fail_action    = 2;

-- 4) schedule: every day at 02:00:00 ------------------------------------------------
EXEC msdb.dbo.sp_add_schedule
     @schedule_name         = N'Every day at 02:00',
     @freq_type             = 4,         -- 4 = daily
     @freq_interval         = 1,         -- every 1 day
     @active_start_time     = 020000;    -- HHMMSS

EXEC msdb.dbo.sp_attach_schedule
     @job_name      = N'FreelancersDB_Daily_ETL',
     @schedule_name = N'Every day at 02:00';

-- 5) target server (this instance) -----------------------------------------------------
EXEC msdb.dbo.sp_add_jobserver @job_name = N'FreelancersDB_Daily_ETL', @server_name = N'(LOCAL)';
GO

PRINT 'Step 3 done: job FreelancersDB_Daily_ETL created and scheduled for 02:00 daily.';
GO

/* ---------------------------------------------------------------------
   MONITORING / MANUAL TEST
   -- start the job right now (do not wait for 02:00):
   EXEC msdb.dbo.sp_start_job @job_name = N'FreelancersDB_Daily_ETL';

   -- job and schedule definition:
   SELECT j.name, j.enabled, s.name AS schedule_name, s.freq_type, s.active_start_time
   FROM msdb.dbo.sysjobs j
   JOIN msdb.dbo.sysjobschedules js ON js.job_id = j.job_id
   JOIN msdb.dbo.sysschedules s     ON s.schedule_id = js.schedule_id
   WHERE j.name = N'FreelancersDB_Daily_ETL';

   -- history (run_status 1 = succeeded, 0 = failed):
   SELECT j.name, h.step_id, h.step_name, h.run_status, h.run_date, h.run_time, h.message
   FROM msdb.dbo.sysjobhistory h JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
   WHERE j.name = N'FreelancersDB_Daily_ETL' ORDER BY h.instance_id DESC;
   --------------------------------------------------------------------- */
