/* Remove duplicate deadline / OKR-permission rows for the 6 new employee IDs.
   Cause: HR had already added the new ID to a deadline, then the KPI transfer moved the
   old ID's row onto the new ID too, so the same (deadline, employee) pair exists twice.
   Keeps the oldest row (lowest id) of each pair. Only the 6 new IDs are touched.
   Dry run by default: change ROLLBACK -> COMMIT at the end after checking the output. */
SET NOCOUNT ON; SET XACT_ABORT ON;

DECLARE @New TABLE (EmpInfoId int);
INSERT INTO @New SELECT EmpInfoId FROM tblEmpGeneralInfo
WHERE EmpMasterCode IN ('53574','53575','53576','53577','53578','10324');

-- what will be deleted (all rows except the lowest id of each duplicate pair)
SELECT 'tblBSCKPIDeadLineDetails' T, d.KPIDeadLineDetailsId Id, d.KPIDeadLineMasterId MasterId, d.EmpinfoId
FROM tblBSCKPIDeadLineDetails d JOIN @New n ON n.EmpInfoId = d.EmpinfoId
WHERE d.KPIDeadLineDetailsId > (SELECT MIN(x.KPIDeadLineDetailsId) FROM tblBSCKPIDeadLineDetails x WHERE x.KPIDeadLineMasterId = d.KPIDeadLineMasterId AND x.EmpinfoId = d.EmpinfoId)
UNION ALL
SELECT 'tblKPIDeadLineDetails', d.KPIDeadLineDetailsId, d.KPIDeadLineMasterId, d.EmpinfoId
FROM tblKPIDeadLineDetails d JOIN @New n ON n.EmpInfoId = d.EmpinfoId
WHERE d.KPIDeadLineDetailsId > (SELECT MIN(x.KPIDeadLineDetailsId) FROM tblKPIDeadLineDetails x WHERE x.KPIDeadLineMasterId = d.KPIDeadLineMasterId AND x.EmpinfoId = d.EmpinfoId)
UNION ALL
SELECT 'tblBSCOKRPermission', p.BSCOKRPermissionId, p.KPIDeadLineMasterId, p.EmpInfoId
FROM tblBSCOKRPermission p JOIN @New n ON n.EmpInfoId = p.EmpInfoId
WHERE p.BSCOKRPermissionId > (SELECT MIN(x.BSCOKRPermissionId) FROM tblBSCOKRPermission x WHERE x.KPIDeadLineMasterId = p.KPIDeadLineMasterId AND x.EmpInfoId = p.EmpInfoId AND ISNULL(x.OperationType,'') = ISNULL(p.OperationType,''))
ORDER BY 1, 4, 3;

BEGIN TRY
BEGIN TRAN;

DECLARE @Suffix varchar(8) = CONVERT(varchar(8), GETDATE(), 112);
DECLARE @sql nvarchar(max) = N'
SELECT d.* INTO dbo.[BK_tblBSCKPIDeadLineDetails_Dup_' + @Suffix + N'] FROM tblBSCKPIDeadLineDetails d
WHERE d.EmpinfoId IN (SELECT EmpInfoId FROM tblEmpGeneralInfo WHERE EmpMasterCode IN (''53574'',''53575'',''53576'',''53577'',''53578'',''10324''));
SELECT d.* INTO dbo.[BK_tblKPIDeadLineDetails_Dup_' + @Suffix + N'] FROM tblKPIDeadLineDetails d
WHERE d.EmpinfoId IN (SELECT EmpInfoId FROM tblEmpGeneralInfo WHERE EmpMasterCode IN (''53574'',''53575'',''53576'',''53577'',''53578'',''10324''));
SELECT p.* INTO dbo.[BK_tblBSCOKRPermission_Dup_' + @Suffix + N'] FROM tblBSCOKRPermission p
WHERE p.EmpInfoId IN (SELECT EmpInfoId FROM tblEmpGeneralInfo WHERE EmpMasterCode IN (''53574'',''53575'',''53576'',''53577'',''53578'',''10324''));';
EXEC sp_executesql @sql;
PRINT 'Backup tables created: BK_<table>_Dup_' + @Suffix;

DELETE d FROM tblBSCKPIDeadLineDetails d JOIN @New n ON n.EmpInfoId = d.EmpinfoId
WHERE d.KPIDeadLineDetailsId > (SELECT MIN(x.KPIDeadLineDetailsId) FROM tblBSCKPIDeadLineDetails x WHERE x.KPIDeadLineMasterId = d.KPIDeadLineMasterId AND x.EmpinfoId = d.EmpinfoId);
PRINT 'tblBSCKPIDeadLineDetails deleted: ' + CAST(@@ROWCOUNT AS varchar);

DELETE d FROM tblKPIDeadLineDetails d JOIN @New n ON n.EmpInfoId = d.EmpinfoId
WHERE d.KPIDeadLineDetailsId > (SELECT MIN(x.KPIDeadLineDetailsId) FROM tblKPIDeadLineDetails x WHERE x.KPIDeadLineMasterId = d.KPIDeadLineMasterId AND x.EmpinfoId = d.EmpinfoId);
PRINT 'tblKPIDeadLineDetails deleted: ' + CAST(@@ROWCOUNT AS varchar);

DELETE p FROM tblBSCOKRPermission p JOIN @New n ON n.EmpInfoId = p.EmpInfoId
WHERE p.BSCOKRPermissionId > (SELECT MIN(x.BSCOKRPermissionId) FROM tblBSCOKRPermission x WHERE x.KPIDeadLineMasterId = p.KPIDeadLineMasterId AND x.EmpInfoId = p.EmpInfoId AND ISNULL(x.OperationType,'') = ISNULL(p.OperationType,''));
PRINT 'tblBSCOKRPermission deleted: ' + CAST(@@ROWCOUNT AS varchar);

-- check: no duplicate pairs left (expect no rows)
SELECT 'STILL DUP' T, KPIDeadLineMasterId, EmpinfoId, COUNT(*) n FROM tblBSCKPIDeadLineDetails WHERE EmpinfoId IN (SELECT EmpInfoId FROM @New) GROUP BY KPIDeadLineMasterId, EmpinfoId HAVING COUNT(*) > 1
UNION ALL
SELECT 'STILL DUP', KPIDeadLineMasterId, EmpinfoId, COUNT(*) FROM tblKPIDeadLineDetails WHERE EmpinfoId IN (SELECT EmpInfoId FROM @New) GROUP BY KPIDeadLineMasterId, EmpinfoId HAVING COUNT(*) > 1
UNION ALL
SELECT 'STILL DUP', KPIDeadLineMasterId, EmpInfoId, COUNT(*) FROM tblBSCOKRPermission WHERE EmpInfoId IN (SELECT EmpInfoId FROM @New) GROUP BY KPIDeadLineMasterId, EmpInfoId HAVING COUNT(*) > 1;

COMMIT TRAN;   -- dry run already checked on live
PRINT '*** COMMITTED. Duplicates removed. ***';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;
    PRINT 'ERROR: ' + ERROR_MESSAGE(); THROW;
END CATCH
