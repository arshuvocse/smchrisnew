/* =====================================================================
   PART 4 - SQL AGENT JOB  Job_SP_Transfer_AllSteps               (msdb)
   Runs every 1 minute, steps in this order (next step on success, quit on failure):
     1 SAP_Hier   2 SAP_Seperation   3 SAP_Update   4 sp_ChildrenMaritialstatus
     5 sp_UpdateHealthcareCompanyForSpTransfer
     6 sp_InsertSpTransferReferenceAndSpecialProcess   7 SAP_RetryHold
   Safe to re-run:
     - job missing : creates job + 7 steps + 1-minute schedule
     - job exists  : nothing is changed, except SAP_RetryHold is appended when missing
   SQL Server Agent must be running for the job to fire.
   ===================================================================== */
USE msdb;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @job sysname = N'Job_SP_Transfer_AllSteps', @db sysname = N'HRIS_SMC_DB';
DECLARE @steps TABLE (n int IDENTITY(1,1), name sysname);
INSERT INTO @steps (name) VALUES (N'SAP_Hier'), (N'SAP_Seperation'), (N'SAP_Update'), (N'sp_ChildrenMaritialstatus'),
    (N'sp_UpdateHealthcareCompanyForSpTransfer'), (N'sp_InsertSpTransferReferenceAndSpecialProcess'), (N'SAP_RetryHold');

DECLARE @missing nvarchar(max) = N'', @n int, @cnt int, @name sysname, @cmd nvarchar(400), @ok int, @last int;
SELECT @missing += name + N' ' FROM @steps WHERE OBJECT_ID(QUOTENAME(@db) + N'.dbo.' + QUOTENAME(name), 'P') IS NULL;
SELECT @cnt = COUNT(*) FROM @steps;

IF @missing <> N''
    PRINT 'PART 4 skipped: procedure(s) not found in ' + @db + ': ' + @missing;
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = @job)
BEGIN
    BEGIN TRAN;
    EXEC dbo.sp_add_job @job_name = @job, @enabled = 1,
         @description = N'SAP -> HRIS sync: runs the SAP transfer procedures in sequence every 1 minute.';
    SET @n = 1;
    WHILE @n <= @cnt
    BEGIN
        SELECT @name = name, @cmd = N'EXEC dbo.' + QUOTENAME(name) + N';' FROM @steps WHERE n = @n;
        SET @ok = CASE WHEN @n < @cnt THEN 3 ELSE 1 END;   -- 3 = go to next step, 1 = quit with success
        EXEC dbo.sp_add_jobstep @job_name = @job, @step_name = @name, @subsystem = N'TSQL', @database_name = @db,
             @command = @cmd, @on_success_action = @ok, @on_fail_action = 2;   -- 2 = quit with failure
        SET @n += 1;
    END
    EXEC dbo.sp_update_job @job_name = @job, @start_step_id = 1;
    EXEC dbo.sp_add_jobschedule @job_name = @job, @name = N'Every 1 minute', @enabled = 1,
         @freq_type = 4, @freq_interval = 1,                  -- daily
         @freq_subday_type = 4, @freq_subday_interval = 1,    -- every 1 minute
         @active_start_time = 0, @active_end_time = 235959;
    EXEC dbo.sp_add_jobserver @job_name = @job, @server_name = N'(local)';
    COMMIT;
    PRINT 'Job ' + @job + ' created with ' + CAST(@cnt AS varchar(5)) + ' steps, every 1 minute';
END
ELSE IF NOT EXISTS (SELECT 1 FROM dbo.sysjobsteps st JOIN dbo.sysjobs j ON j.job_id = st.job_id WHERE j.name = @job AND st.step_name = N'SAP_RetryHold')
BEGIN
    SELECT @last = MAX(st.step_id) FROM dbo.sysjobsteps st JOIN dbo.sysjobs j ON j.job_id = st.job_id WHERE j.name = @job;
    BEGIN TRAN;
    -- previous last step: go to next step on success instead of quitting
    IF @last IS NOT NULL
        EXEC dbo.sp_update_jobstep @job_name = @job, @step_id = @last, @on_success_action = 3;
    EXEC dbo.sp_add_jobstep @job_name = @job, @step_name = N'SAP_RetryHold', @subsystem = N'TSQL', @database_name = @db,
         @command = N'EXEC dbo.[SAP_RetryHold];', @on_success_action = 1, @on_fail_action = 2;
    COMMIT;
    PRINT 'Job exists - step SAP_RetryHold appended';
END
ELSE PRINT 'Job ' + @job + ' already complete - nothing changed';
GO

-- check: steps and schedule
SELECT st.step_id, st.step_name, st.database_name, st.command, st.on_success_action, st.on_fail_action
FROM dbo.sysjobsteps st JOIN dbo.sysjobs j ON j.job_id = st.job_id
WHERE j.name = N'Job_SP_Transfer_AllSteps' ORDER BY st.step_id;
SELECT j.name AS job, j.enabled AS job_enabled, s.name AS schedule, s.enabled AS schedule_enabled, s.freq_subday_interval AS every_n_minutes
FROM dbo.sysjobs j JOIN dbo.sysjobschedules js ON js.job_id = j.job_id JOIN dbo.sysschedules s ON s.schedule_id = js.schedule_id
WHERE j.name = N'Job_SP_Transfer_AllSteps';
GO
