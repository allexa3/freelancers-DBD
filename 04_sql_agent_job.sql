USE msdb;
GO
DECLARE @JobName SYSNAME = N'GlobalFreelancers - Daily ETL';
DECLARE @CsvPath NVARCHAR(4000) = N'C:\Data\global_freelancers_raw.csv';
DECLARE @Command NVARCHAR(MAX) = N'EXEC etl.usp_RunPipeline @CsvPath=N''' + REPLACE(@CsvPath,'''','''''') + N''';';
DECLARE @JobId UNIQUEIDENTIFIER;
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name=@JobName)
    EXEC msdb.dbo.sp_delete_job @job_name=@JobName, @delete_unused_schedule=1;
EXEC msdb.dbo.sp_add_job
    @job_name=@JobName,
    @enabled=1,
    @description=N'Import daily CSV into staging, clean and normalize into 3NF tables.',
    @job_id=@JobId OUTPUT;
EXEC msdb.dbo.sp_add_jobstep
    @job_id=@JobId,
    @step_name=N'Load and process CSV',
    @subsystem=N'TSQL',
    @database_name=N'GlobalFreelancersDB',
    @command=@Command,
    @on_success_action=1,
    @on_fail_action=2;
EXEC msdb.dbo.sp_add_schedule
    @schedule_name=N'GlobalFreelancers - Daily 02:00',
    @enabled=1,
    @freq_type=4,
    @freq_interval=1,
    @active_start_time=020000;
EXEC msdb.dbo.sp_attach_schedule
    @job_id=@JobId,
    @schedule_name=N'GlobalFreelancers - Daily 02:00';
EXEC msdb.dbo.sp_add_jobserver @job_id=@JobId;
GO
