USE GlobalFreelancersDB;
GO
DECLARE @CsvPath NVARCHAR(4000) = N'C:\Data\global_freelancers_raw.csv';
EXEC etl.usp_RunPipeline @CsvPath = @CsvPath;
GO
