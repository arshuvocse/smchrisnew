/* =====================================================================
   HRIS : SAP sync + spouse + clearance forwarding + sap06 web user + Agent job - full deploy script
   Built by Export-SapProcedures.ps1 on 2026-11-13 15:22; procedures read from NASA-PC\MSSQLSERVER2019 / HRIS_SMC_DB.
   Run on database HRIS_SMC_DB. Needs SQL Server 2012 or newer and database compatibility
   level 110 or higher (the procedures use TRY_CONVERT). Safe to re-run.
   Take a database backup before running on a live server.
   ===================================================================== */
-- Stops the whole script on the wrong database or on a server that cannot compile the procedures.
DECLARE @major int, @compat int;
SET @major = @@MICROSOFTVERSION / 0x01000000;
SELECT @compat = compatibility_level FROM sys.databases WHERE database_id = DB_ID();
IF OBJECT_ID('dbo.tblEmpGeneralInfo') IS NULL OR OBJECT_ID('dbo.tbl_Sap_EmployeeGeneralInfo') IS NULL
BEGIN
    RAISERROR('Wrong database: this is not the HRIS database. Nothing was run.', 16, 1);
    SET NOEXEC ON;
END
ELSE IF @major < 11 OR @compat < 110
BEGIN
    RAISERROR('Needs SQL Server 2012+ (version 11) and compatibility level 110+. This server: version %d, compatibility level %d. Nothing was run.', 16, 1, @major, @compat);
    SET NOEXEC ON;
END
GO
/* =====================================================================
   PART 1 - TABLES AND SPOUSE DATA              (database: HRIS_SMC_DB)
   Safe to re-run: every step checks first.
   No DROP. The only DELETE is the tblSpouse duplicate clean-up, and it
   runs once, inside a transaction, after a full backup of the table.
   ===================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- 1. Sync log: why a SAP row was held / failed -------------------------
IF OBJECT_ID('dbo.tbl_SAP_SyncLog') IS NULL
BEGIN
    CREATE TABLE dbo.tbl_SAP_SyncLog (
        LogId     int IDENTITY(1,1) NOT NULL CONSTRAINT PK_tbl_SAP_SyncLog PRIMARY KEY,
        SapEmpId  int NULL,
        Pernr     nvarchar(50) NULL,
        Action    nvarchar(20) NULL,
        Step      nvarchar(50) NOT NULL,
        Outcome   nvarchar(20) NOT NULL,   -- Hold | Error | Warning | Skipped
        Message   nvarchar(max) NULL,
        LogTime   datetime NOT NULL CONSTRAINT DF_tbl_SAP_SyncLog_LogTime DEFAULT (GETDATE())
    );
    PRINT 'tbl_SAP_SyncLog created';
END
ELSE PRINT 'tbl_SAP_SyncLog already exists - skipped';
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tbl_SAP_SyncLog') AND name = 'IX_tbl_SAP_SyncLog_SapEmp_Time')
    CREATE INDEX IX_tbl_SAP_SyncLog_SapEmp_Time ON dbo.tbl_SAP_SyncLog (SapEmpId, LogTime);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tbl_SAP_SyncLog') AND name = 'IX_tbl_SAP_SyncLog_Time')
    CREATE INDEX IX_tbl_SAP_SyncLog_Time ON dbo.tbl_SAP_SyncLog (LogTime);
GO

-- 2. tblSpouse becomes the multi-spouse table --------------------------
-- 2a. one row per (employee, spouse no): backup, dedupe, migrate first spouse, unique index.
--     Runs only while the unique index is missing, so a second run does nothing.
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tblSpouse') AND name = 'UX_tblSpouse_Emp_SNo')
BEGIN
    BEGIN TRAN;

    IF OBJECT_ID('dbo.tblSpouse_bak_20261110') IS NULL
    BEGIN
        SELECT * INTO dbo.tblSpouse_bak_20261110 FROM dbo.tblSpouse;
        PRINT 'tblSpouse backup rows: ' + CAST(@@ROWCOUNT AS varchar(20));
    END

    -- keep the newest row per (EmpInfoId, SNo)
    DELETE s FROM dbo.tblSpouse s
    WHERE s.SpouseId NOT IN (SELECT MAX(SpouseId) FROM dbo.tblSpouse GROUP BY EmpInfoId, ISNULL(SNo, ''));
    PRINT 'tblSpouse duplicate rows removed: ' + CAST(@@ROWCOUNT AS varchar(20));

    -- first spouse from tblEmpGeneralInfo for employees that have no tblSpouse row yet
    INSERT INTO dbo.tblSpouse (SNo, SName, SDob, SDType, EmpInfoId)
    SELECT '01', LTRIM(RTRIM(e.SpouseName)), e.SpouseDateOfBirth, NULL, e.EmpInfoId
    FROM dbo.tblEmpGeneralInfo e
    WHERE ISNULL(e.SpouseName, '') <> ''
      AND NOT EXISTS (SELECT 1 FROM dbo.tblSpouse s WHERE s.EmpInfoId = e.EmpInfoId);
    PRINT 'tblSpouse rows migrated from tblEmpGeneralInfo: ' + CAST(@@ROWCOUNT AS varchar(20));

    -- nvarchar(max) cannot be an index key. Fails (and rolls everything back) if any SNo is longer than 20.
    ALTER TABLE dbo.tblSpouse ALTER COLUMN SNo nvarchar(20) NULL;
    CREATE UNIQUE INDEX UX_tblSpouse_Emp_SNo ON dbo.tblSpouse (EmpInfoId, SNo);

    COMMIT;
    PRINT 'tblSpouse unique index created';
END
ELSE PRINT 'UX_tblSpouse_Emp_SNo already exists - tblSpouse dedupe/migration skipped';
GO

-- 2b. extra columns used by the web spouse screens
IF COL_LENGTH('dbo.tblSpouse', 'SpouseMaxEducation') IS NULL ALTER TABLE dbo.tblSpouse ADD SpouseMaxEducation int NULL;
IF COL_LENGTH('dbo.tblSpouse', 'SpouseOccupation')   IS NULL ALTER TABLE dbo.tblSpouse ADD SpouseOccupation int NULL;
IF COL_LENGTH('dbo.tblSpouse', 'IsActive')           IS NULL ALTER TABLE dbo.tblSpouse ADD IsActive bit NOT NULL CONSTRAINT DF_tblSpouse_IsActive DEFAULT (1);
IF COL_LENGTH('dbo.tblSpouse', 'EntryDate')          IS NULL ALTER TABLE dbo.tblSpouse ADD EntryDate datetime NULL;
IF COL_LENGTH('dbo.tblSpouse', 'UpdateDate')         IS NULL ALTER TABLE dbo.tblSpouse ADD UpdateDate datetime NULL;
GO

-- 2c. copy education / occupation of the first spouse (only where still empty)
UPDATE s
SET s.SpouseMaxEducation = e.SpouseMaxEducation, s.SpouseOccupation = e.SpouseOccupation
FROM dbo.tblSpouse s
JOIN dbo.tblEmpGeneralInfo e ON e.EmpInfoId = s.EmpInfoId
WHERE s.SNo = '01' AND s.SpouseMaxEducation IS NULL AND s.SpouseOccupation IS NULL
  AND (e.SpouseMaxEducation IS NOT NULL OR e.SpouseOccupation IS NOT NULL);
PRINT 'tblSpouse education/occupation copied: ' + CAST(@@ROWCOUNT AS varchar(20));
GO

/* Rollback of step 2 (only if needed, and only before new spouse rows are entered):
   compare with dbo.tblSpouse_bak_20261110, which holds the table as it was before 2a. */

-- 3. Clearance forwarding tables ---------------------------------------
IF OBJECT_ID('dbo.tblClearanceForwardingMaster') IS NULL
BEGIN
    CREATE TABLE dbo.tblClearanceForwardingMaster (
        ClearanceForwardingId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblClearanceForwardingMaster PRIMARY KEY,
        CompanyId INT NOT NULL,
        EmployeeId BIGINT NOT NULL,        -- the supervisor/forwarder (tblEmpGeneralInfo.EmpInfoId)
        ForwardedBy INT NOT NULL,          -- Session["UserId"]
        ForwardedDate DATETIME NOT NULL,
        Status VARCHAR(20) NOT NULL CONSTRAINT DF_tblClearanceForwardingMaster_Status DEFAULT ('Forwarded'),
        Remarks NVARCHAR(500) NULL,
        EntryBy NVARCHAR(50) NULL,
        EntryDate DATETIME NULL,
        UpdateBy NVARCHAR(50) NULL,
        UpdateDate DATETIME NULL
    );
    PRINT 'tblClearanceForwardingMaster created';
END
GO
IF OBJECT_ID('dbo.tblClearanceForwardingDetail') IS NULL
BEGIN
    CREATE TABLE dbo.tblClearanceForwardingDetail (
        ClearanceForwardingDetailId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_tblClearanceForwardingDetail PRIMARY KEY,
        ClearanceForwardingId INT NOT NULL CONSTRAINT FK_tblClearanceForwardingDetail_Master REFERENCES dbo.tblClearanceForwardingMaster(ClearanceForwardingId),
        SupervisedEmployeeId BIGINT NOT NULL,   -- tblEmpGeneralInfo.EmpInfoId
        Status VARCHAR(20) NOT NULL CONSTRAINT DF_tblClearanceForwardingDetail_Status DEFAULT ('Pending'),
        CompletedBy BIGINT NULL,
        CompletedDate DATETIME NULL,
        OrderNo INT NULL
    );
    PRINT 'tblClearanceForwardingDetail created';
END
GO
-- columns added after the first release (for a database that has the older table)
IF COL_LENGTH('dbo.tblClearanceForwardingDetail', 'CompletedBy')   IS NULL ALTER TABLE dbo.tblClearanceForwardingDetail ADD CompletedBy BIGINT NULL;
IF COL_LENGTH('dbo.tblClearanceForwardingDetail', 'CompletedDate') IS NULL ALTER TABLE dbo.tblClearanceForwardingDetail ADD CompletedDate DATETIME NULL;
IF COL_LENGTH('dbo.tblClearanceForwardingDetail', 'OrderNo')       IS NULL ALTER TABLE dbo.tblClearanceForwardingDetail ADD OrderNo INT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tblClearanceForwardingMaster') AND name = 'IX_tblClearanceForwardingMaster_EmpStatus')
    CREATE INDEX IX_tblClearanceForwardingMaster_EmpStatus ON dbo.tblClearanceForwardingMaster (EmployeeId, Status) INCLUDE (ClearanceForwardingId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tblClearanceForwardingDetail') AND name = 'IX_tblClearanceForwardingDetail_MasterId')
    CREATE INDEX IX_tblClearanceForwardingDetail_MasterId ON dbo.tblClearanceForwardingDetail (ClearanceForwardingId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.tblClearanceForwardingDetail') AND name = 'IX_tblClearanceForwardingDetail_SupEmp')
    CREATE INDEX IX_tblClearanceForwardingDetail_SupEmp ON dbo.tblClearanceForwardingDetail (SupervisedEmployeeId, Status) INCLUDE (OrderNo, ClearanceForwardingId);
GO

/* =====================================================================
   CHECK BEFORE PART 2 - every table and column the procedures below read or write
   must exist in this database (261 items, taken from NASA-PC\MSSQLSERVER2019 / HRIS_SMC_DB).
   If one is missing, nothing from here on is run: no procedure is changed.
   ===================================================================== */
DECLARE @miss nvarchar(max);
SET @miss = N'';
SELECT @miss = @miss + N'   ' + v.t + ISNULL(N'.' + v.c, N'') + NCHAR(13) + NCHAR(10)
FROM (VALUES
 (N'tbl_ReimbursmentFormMaster_HealthCare', NULL),
 (N'tbl_ReimbursmentFormMaster_HealthCare', N'EmpInfoId'),
 (N'tbl_ReimbursmentFormMaster_HealthCare', N'EmpMasterCode'),
 (N'tbl_SAP_Child', NULL),
 (N'tbl_SAP_Child', N'CDob'),
 (N'tbl_SAP_Child', N'CDod'),
 (N'tbl_SAP_Child', N'CDType'),
 (N'tbl_SAP_Child', N'CGen'),
 (N'tbl_SAP_Child', N'CName'),
 (N'tbl_SAP_Child', N'CNo'),
 (N'tbl_SAP_Child', N'EmpId'),
 (N'tbl_Sap_EmployeeGeneralInfo', NULL),
 (N'tbl_Sap_EmployeeGeneralInfo', N'ActDate'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Action'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'ActionReason'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'CompCode'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'DepartName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'DeptId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'DesigId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'DivId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'DivName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Doj'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Email'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'EmpCat'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'EmpId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'EmpTypeId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'FDob'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'FDod'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'FDType'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'FName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Gender'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'IsSpTransfer'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'kpiApprId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'MDob'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'MDod'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'MDType'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'MName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Mobile'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Name'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Office'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'OfficeName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Pernr'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Place'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'PreviousEmpCode'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Project'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'ProjectId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'ReportId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'SalGrade'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'SalStep'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'SectionId'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'SectionName'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'ServerDateTime'),
 (N'tbl_Sap_EmployeeGeneralInfo', N'Status'),
 (N'tbl_SAP_Spouse', NULL),
 (N'tbl_SAP_Spouse', N'EmpId'),
 (N'tbl_SAP_Spouse', N'SDob'),
 (N'tbl_SAP_Spouse', N'SDod'),
 (N'tbl_SAP_Spouse', N'SDType'),
 (N'tbl_SAP_Spouse', N'SName'),
 (N'tbl_SAP_Spouse', N'SNo'),
 (N'tbl_SAP_SyncLog', NULL),
 (N'tbl_SAP_SyncLog', N'Action'),
 (N'tbl_SAP_SyncLog', N'LogId'),
 (N'tbl_SAP_SyncLog', N'LogTime'),
 (N'tbl_SAP_SyncLog', N'Message'),
 (N'tbl_SAP_SyncLog', N'Outcome'),
 (N'tbl_SAP_SyncLog', N'Pernr'),
 (N'tbl_SAP_SyncLog', N'SapEmpId'),
 (N'tbl_SAP_SyncLog', N'Step'),
 (N'tblClearanceForwardingDetail', NULL),
 (N'tblClearanceForwardingDetail', N'ClearanceForwardingDetailId'),
 (N'tblClearanceForwardingDetail', N'ClearanceForwardingId'),
 (N'tblClearanceForwardingDetail', N'CompletedBy'),
 (N'tblClearanceForwardingDetail', N'CompletedDate'),
 (N'tblClearanceForwardingDetail', N'OrderNo'),
 (N'tblClearanceForwardingDetail', N'Status'),
 (N'tblClearanceForwardingDetail', N'SupervisedEmployeeId'),
 (N'tblClearanceForwardingMaster', NULL),
 (N'tblClearanceForwardingMaster', N'ClearanceForwardingId'),
 (N'tblClearanceForwardingMaster', N'CompanyId'),
 (N'tblClearanceForwardingMaster', N'EmployeeId'),
 (N'tblClearanceForwardingMaster', N'EntryBy'),
 (N'tblClearanceForwardingMaster', N'EntryDate'),
 (N'tblClearanceForwardingMaster', N'ForwardedBy'),
 (N'tblClearanceForwardingMaster', N'ForwardedDate'),
 (N'tblClearanceForwardingMaster', N'Remarks'),
 (N'tblClearanceForwardingMaster', N'Status'),
 (N'tblClearanceForwardingMaster', N'UpdateBy'),
 (N'tblClearanceForwardingMaster', N'UpdateDate'),
 (N'tblCommiteeSetupDetails', NULL),
 (N'tblCommiteeSetupDetails', N'EmpInfoId'),
 (N'tblCompanyInfo', NULL),
 (N'tblCompanyInfo', N'CompanyId'),
 (N'tblCompanyInfo', N'CompanyName'),
 (N'tblCompanyInfo', N'SAP_ComCode'),
 (N'tblDepartedInfo', NULL),
 (N'tblDepartedInfo', N'DeathofDate'),
 (N'tblDepartedInfo', N'EmpInfoId'),
 (N'tblDepartedInfo', N'Name'),
 (N'tblDepartedInfo', N'Relative'),
 (N'tblDepartment', NULL),
 (N'tblDepartment', N'DepartmentId'),
 (N'tblDepartment', N'DepartmentName'),
 (N'tblDepartment', N'SAP_Code'),
 (N'tblDesignation', NULL),
 (N'tblDesignation', N'CompanyId'),
 (N'tblDesignation', N'Description'),
 (N'tblDesignation', N'Designation'),
 (N'tblDesignation', N'DesignationId'),
 (N'tblDesignation', N'EntryDate'),
 (N'tblDesignation', N'IsActive'),
 (N'tblDesignation', N'Remarks'),
 (N'tblDesignation', N'SalaryGradeId'),
 (N'tblDivision', NULL),
 (N'tblDivision', N'DivisionId'),
 (N'tblDivision', N'DivisionName'),
 (N'tblDivision', N'SAP_Code'),
 (N'tblEmpAllRefference', NULL),
 (N'tblEmpAllRefference', N'EmployeeId'),
 (N'tblEmpAllRefference', N'RefferenceEmpId'),
 (N'tblEmpAllRefference', N'ShowCompany'),
 (N'tblEmpCategory', NULL),
 (N'tblEmpCategory', N'EmpCategoryId'),
 (N'tblEmpCategory', N'EmpCategoryName'),
 (N'tblEmpChildren', NULL),
 (N'tblEmpChildren', N'ChildrenDOB'),
 (N'tblEmpChildren', N'ChildrenGender'),
 (N'tblEmpChildren', N'ChildrenMaritalStatus'),
 (N'tblEmpChildren', N'ChildrenName'),
 (N'tblEmpChildren', N'cNo'),
 (N'tblEmpChildren', N'EmpChildrenId'),
 (N'tblEmpChildren', N'EmpInfoId'),
 (N'tblEmpChildren', N'IsActive'),
 (N'tblEmpGeneralInfo', NULL),
 (N'tblEmpGeneralInfo', N'ActionStatus'),
 (N'tblEmpGeneralInfo', N'CompanyId'),
 (N'tblEmpGeneralInfo', N'DateOfBirth'),
 (N'tblEmpGeneralInfo', N'DateOfJoin'),
 (N'tblEmpGeneralInfo', N'DepartmentId'),
 (N'tblEmpGeneralInfo', N'DesignationId'),
 (N'tblEmpGeneralInfo', N'DivisionId'),
 (N'tblEmpGeneralInfo', N'DivisionWId'),
 (N'tblEmpGeneralInfo', N'EmpCategoryId'),
 (N'tblEmpGeneralInfo', N'EmpInfoId'),
 (N'tblEmpGeneralInfo', N'EmployeeStatus'),
 (N'tblEmpGeneralInfo', N'EmpMasterCode'),
 (N'tblEmpGeneralInfo', N'EmpName'),
 (N'tblEmpGeneralInfo', N'EmpTypeId'),
 (N'tblEmpGeneralInfo', N'EntryDate'),
 (N'tblEmpGeneralInfo', N'FatherDOB'),
 (N'tblEmpGeneralInfo', N'FatherName'),
 (N'tblEmpGeneralInfo', N'Gender'),
 (N'tblEmpGeneralInfo', N'InactiveReason'),
 (N'tblEmpGeneralInfo', N'IsActive'),
 (N'tblEmpGeneralInfo', N'IsSpTransfer'),
 (N'tblEmpGeneralInfo', N'JobLocationId'),
 (N'tblEmpGeneralInfo', N'MotherDOB'),
 (N'tblEmpGeneralInfo', N'MotherName'),
 (N'tblEmpGeneralInfo', N'OfficialEmail'),
 (N'tblEmpGeneralInfo', N'OfficialMobile'),
 (N'tblEmpGeneralInfo', N'ProjectID'),
 (N'tblEmpGeneralInfo', N'ReferenceID'),
 (N'tblEmpGeneralInfo', N'ReportingEmpId'),
 (N'tblEmpGeneralInfo', N'SalaryGradeId'),
 (N'tblEmpGeneralInfo', N'SalaryLoationId'),
 (N'tblEmpGeneralInfo', N'SalaryStepId'),
 (N'tblEmpGeneralInfo', N'SectionId'),
 (N'tblEmpGeneralInfo', N'SMCOldCode'),
 (N'tblEmpGeneralInfo', N'SpouseDateOfBirth'),
 (N'tblEmpGeneralInfo', N'SpouseName'),
 (N'tblEmpGeneralInfo', N'UpdateDate'),
 (N'tblEmployeeJobLeft', NULL),
 (N'tblEmployeeJobLeft', N'AutoProcess'),
 (N'tblEmployeeJobLeft', N'CompanyId'),
 (N'tblEmployeeJobLeft', N'EmployeeId'),
 (N'tblEmployeeJobLeft', N'IsClearanceForm'),
 (N'tblEmployeeJobLeft', N'IsExitInterview'),
 (N'tblEmployeeJobLeft', N'JobLeftDate'),
 (N'tblEmployeeJobLeft', N'JobLeftTypeId'),
 (N'tblEmployeeJobLeft', N'Reason'),
 (N'tblEmployeeJobLeft', N'SubmissionDate'),
 (N'tblEmployeeType', NULL),
 (N'tblEmployeeType', N'EmpTypeId'),
 (N'tblEmployeeType', N'EmpTypeSAP_Code'),
 (N'tblEmpSpecialTransfer', NULL),
 (N'tblEmpSpecialTransfer', N'EditView'),
 (N'tblEmpSpecialTransfer', N'EditViewComId'),
 (N'tblEmpSpecialTransfer', N'EmployeeId'),
 (N'tblEmpSpecialTransfer', N'EmpTransferAndRedesignationId'),
 (N'tblEmpSpecialTransfer', N'FullTransfer'),
 (N'tblEmpSpecialTransfer', N'IsBothRecordView'),
 (N'tblEmpSpecialTransfer', N'IsELRecordView'),
 (N'tblEmpSpecialTransfer', N'IsSMCRecordView'),
 (N'tblEmpSpecialTransfer', N'NewEmployeeId'),
 (N'tblEmpSpecialTransfer', N'OnlyView'),
 (N'tblEmpSpecialTransfer', N'OnlyViewComId'),
 (N'tblEmpSpecialTransfer', N'RecordUpdateTypeSalaryTransfer'),
 (N'tblEmpSpecialTransfer', N'RegularTransfer'),
 (N'tblEmpSpecialTransfer', N'SalaryTransfer'),
 (N'tblEmpSpecialTransfer', N'SpecialTransfer'),
 (N'tblJobLeftType', NULL),
 (N'tblJobLeftType', N'JobLeftType'),
 (N'tblJobLeftType', N'JobLeftTypeId'),
 (N'tblJobLeftType', N'SAPMappingCode'),
 (N'tblJobLocation', NULL),
 (N'tblJobLocation', N'Code'),
 (N'tblJobLocation', N'Description'),
 (N'tblJobLocation', N'EntryDate'),
 (N'tblJobLocation', N'IsActive'),
 (N'tblJobLocation', N'JobLocationID'),
 (N'tblJobLocation', N'Location'),
 (N'tblJobLocation', N'Remarks'),
 (N'tblJobLocation', N'SalaryLoationId'),
 (N'tblProjectSetup', NULL),
 (N'tblProjectSetup', N'CompanyId'),
 (N'tblProjectSetup', N'EntryBy'),
 (N'tblProjectSetup', N'EntryDate'),
 (N'tblProjectSetup', N'IsActive'),
 (N'tblProjectSetup', N'ProjectDescription'),
 (N'tblProjectSetup', N'ProjectId'),
 (N'tblProjectSetup', N'ProjectName'),
 (N'tblProjectSetup', N'Remarks'),
 (N'tblSalaryGrade', NULL),
 (N'tblSalaryGrade', N'GradeCode'),
 (N'tblSalaryGrade', N'SalaryGradeId'),
 (N'tblSalaryLocation', NULL),
 (N'tblSalaryLocation', N'ComID'),
 (N'tblSalaryLocation', N'Description'),
 (N'tblSalaryLocation', N'EntryDate'),
 (N'tblSalaryLocation', N'IsActive'),
 (N'tblSalaryLocation', N'JoinIdSalaryLocation'),
 (N'tblSalaryLocation', N'Remarks'),
 (N'tblSalaryLocation', N'SalaryLoationId'),
 (N'tblSalaryLocation', N'SalaryLocation'),
 (N'tblSalaryStep', NULL),
 (N'tblSalaryStep', N'SalaryGradeId'),
 (N'tblSalaryStep', N'SalaryStepId'),
 (N'tblSalaryStep', N'SalaryStepName'),
 (N'tblSection', NULL),
 (N'tblSection', N'Sec_SAPCode'),
 (N'tblSection', N'SectionId'),
 (N'tblSection', N'SectionName'),
 (N'tblSpouse', NULL),
 (N'tblSpouse', N'EmpInfoId'),
 (N'tblSpouse', N'EntryDate'),
 (N'tblSpouse', N'IsActive'),
 (N'tblSpouse', N'SDob'),
 (N'tblSpouse', N'SDod'),
 (N'tblSpouse', N'SDType'),
 (N'tblSpouse', N'SName'),
 (N'tblSpouse', N'SNo'),
 (N'tblSpouse', N'UpdateDate'),
 (N'tblSupevisorMenuApproval', NULL),
 (N'tblSupevisorMenuApproval', N'CompanyId'),
 (N'tblSupevisorMenuApproval', N'EmpInfoId'),
 (N'tblSupevisorMenuApproval', N'EntryDate'),
 (N'tblSupevisorMenuApproval', N'FromEmpInfoId'),
 (N'tblSupevisorMenuApproval', N'IsAllEmployee'),
 (N'tblUser', NULL),
 (N'tblUser', N'UserId'),
 (N'tblUser', N'UserName')
) v(t, c)
WHERE (v.c IS NULL AND OBJECT_ID(N'dbo.' + QUOTENAME(v.t)) IS NULL)
   OR (v.c IS NOT NULL AND OBJECT_ID(N'dbo.' + QUOTENAME(v.t)) IS NOT NULL AND COL_LENGTH(N'dbo.' + QUOTENAME(v.t), v.c) IS NULL);
IF @miss <> N''
BEGIN
    PRINT N'MISSING in this database (table, or table.column):';
    PRINT @miss;
    RAISERROR(N'PART 2, 3 and 4 were NOT run: the tables/columns listed above are missing. No procedure was changed.', 16, 1);
    SET NOEXEC ON;
END
ELSE PRINT N'Check passed: all tables and columns needed by the procedures exist';
GO

/* =====================================================================
   PART 2 - STORED PROCEDURES AND VIEW
   A missing object is first created empty, then every object is set with
   ALTER: no DROP, permissions are kept, works on SQL Server 2012+.
   ===================================================================== */
GO
-- ---------------------------------------------------------------- sp_SAP_Log
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_SAP_Log', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_SAP_Log] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_SAP_Log
    @SapEmpId int,
    @Step     nvarchar(50),
    @Outcome  nvarchar(20),
    @Message  nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.tbl_SAP_SyncLog (SapEmpId, Pernr, Action, Step, Outcome, Message)
    SELECT @SapEmpId, LEFT(Pernr,50), LEFT(Action,20), @Step, @Outcome, @Message
    FROM dbo.tbl_Sap_EmployeeGeneralInfo WHERE EmpId = @SapEmpId;
    IF @@ROWCOUNT = 0
        INSERT INTO dbo.tbl_SAP_SyncLog (SapEmpId, Step, Outcome, Message) VALUES (@SapEmpId, @Step, @Outcome, @Message);
END
GO
-- ---------------------------------------------------------------- vw_SAP_SyncStatus
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.vw_SAP_SyncStatus', N'V') IS NULL EXEC(N'CREATE VIEW dbo.[vw_SAP_SyncStatus] AS SELECT 1 AS x;');
GO
-- Every SAP row that has not reached HRIS, with the last reason logged for it.
ALTER VIEW dbo.vw_SAP_SyncStatus AS
SELECT s.EmpId AS SapEmpId, s.Pernr, s.Name, s.Action, s.Status, s.ServerDateTime,
       l.Outcome AS LastOutcome, l.Message AS LastMessage, l.LogTime AS LastLogTime
FROM dbo.tbl_Sap_EmployeeGeneralInfo s
OUTER APPLY (SELECT TOP 1 Outcome, Message, LogTime FROM dbo.tbl_SAP_SyncLog l WHERE l.SapEmpId = s.EmpId ORDER BY l.LogId DESC) l
WHERE s.Status <> 'Approved';
GO
-- ---------------------------------------------------------------- SAP_RetryHold
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.SAP_RetryHold', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[SAP_RetryHold] AS RETURN 0;');
GO
-- Job step: re-queue held rows once an hour. A row still unresolved goes back to Hold with a fresh log line.
ALTER PROCEDURE dbo.SAP_RetryHold
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE s SET Status = '1'
    FROM dbo.tbl_Sap_EmployeeGeneralInfo s
    WHERE s.Status = 'Hold'
      AND NOT EXISTS (SELECT 1 FROM dbo.tbl_SAP_SyncLog l WHERE l.SapEmpId = s.EmpId AND l.LogTime > DATEADD(minute, -60, GETDATE()));
END
GO
-- ---------------------------------------------------------------- sp_Save_Insert_EmployeeInformationSap_To_System
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Save_Insert_EmployeeInformationSap_To_System', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Save_Insert_EmployeeInformationSap_To_System] AS RETURN 0;');
GO
ALTER PROCEDURE [dbo].[sp_Save_Insert_EmployeeInformationSap_To_System]       
	   @Pernr  nvarchar(max)=NULL  ,
	   @ServerDate  date=NULL 		  
AS
BEGIN
IF EXISTS(SELECT  Pernr from  tbl_Sap_EmployeeGeneralInfo WHERE Pernr=@Pernr  AND Action ='HR' and Status!='Approved' and convert(date,ServerDateTime) = convert(date,@ServerDate))
BEGIN 

IF EXISTS(SELECT  EmpMasterCode from  tblEmpGeneralInfo WHERE LTRIM(Rtrim(EmpMasterCode))=LTRIM(Rtrim(@Pernr))   )
BEGIN 
EXEC	 [dbo].[sp_Update_EmployeeInformationSap_To_System]
		@Pernr =  @Pernr ,@ServerDate= @ServerDate

end
else
BEGIN 
DECLARE @ComId INT = null
DECLARE @empTypeId INT = null
DECLARE @DIV INT = null
DECLARE @DIVWingId INT = null
DECLARE @SectionId  INT = null
DECLARE @DGs int = 0
DECLARE @Dept INT = null
DECLARE @Salaryocation INT = 0
DECLARE @PlaceId int = 0
DECLARE @gender nvarchar(max) = null
DECLARE @PreviousEmpCode nvarchar(max) = null
DECLARE @ReportingId INT = null
DECLARE @KPIApproveId INT = null
DECLARE @PreEmpId INT = null
DECLARE @isSep bit = null
DECLARE @Doj date = null


DECLARE @SalaryGradeId INT=0
DECLARE @SalaryStepId INT= 0
DECLARE @CAT INT= null
DECLARE @SapEmpId INT = NULL
select top 1 @SapEmpId=EmpId from  tbl_Sap_EmployeeGeneralInfo  WHERE Pernr=@Pernr  and convert(date,ServerDateTime) = convert(date,@ServerDate)  and   Action ='HR'   AND     Status!='Approved' order by EmpId desc


SELECT @PreviousEmpCode=PreviousEmpCode
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE EmpId=@SapEmpId


SELECT @ComId=CompanyId from tblCompanyInfo Where SAP_ComCode IN (SELECT  CompCode from  tbl_Sap_EmployeeGeneralInfo WHERE    (CompCode IS NOT NULL AND CompCode <> '') and  EmpId=@SapEmpId)
SELECT @empTypeId=EmpTypeId from tblEmployeeType Where EmpTypeSAP_Code IN (SELECT  EmpTypeId from  tbl_Sap_EmployeeGeneralInfo WHERE  (EmpTypeId IS NOT NULL AND EmpTypeId <> '')  and  EmpId=@SapEmpId)
SELECT @DIV=DivisionId from tblDivision Where SAP_Code IN (SELECT  DivId from  tbl_Sap_EmployeeGeneralInfo WHERE  (DivId IS NOT NULL AND DivId <> '')  and  EmpId=@SapEmpId)
UPDATE d SET d.DivisionName = s.DivName FROM tblDivision d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.DivisionId=@DIV AND ISNULL(s.DivName,'')<>'' AND d.DivisionName<>s.DivName
SELECT @gender=gender   from  tbl_Sap_EmployeeGeneralInfo WHERE  (gender IS NOT NULL AND gender <> '')  and  EmpId=@SapEmpId
BEGIN TRY
   
    SELECT @isSep = ISNULL(IsSpTransfer, 0)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE (IsSpTransfer IS NOT NULL AND IsSpTransfer <> '') and  EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH


BEGIN TRY
   
    SELECT @Doj = ISNULL(Doj, null)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE  (Doj IS NOT NULL AND Doj <> '')  and  EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH

SELECT @Dept=DepartmentId from tblDepartment Where SAP_Code IN (SELECT  DeptId from  tbl_Sap_EmployeeGeneralInfo WHERE (DeptId IS NOT NULL AND DeptId <> '')  and  EmpId=@SapEmpId)
UPDATE d SET d.DepartmentName = s.DepartName FROM tblDepartment d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.DepartmentId=@Dept AND ISNULL(s.DepartName,'')<>'' AND d.DepartmentName<>s.DepartName
SELECT @SectionId = SectionId from tblSection Where Sec_SAPCode IN (SELECT  SectionId from  tbl_Sap_EmployeeGeneralInfo WHERE  (SectionId IS NOT NULL AND SectionId <> '')  and  EmpId=@SapEmpId)
UPDATE d SET d.SectionName = s.SectionName FROM tblSection d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.SectionId=@SectionId AND ISNULL(s.SectionName,'')<>'' AND d.SectionName<>s.SectionName
SELECT @Salaryocation=SalaryLoationId from tblSalaryLocation Where JoinIdSalaryLocation IN (SELECT  Office from  tbl_Sap_EmployeeGeneralInfo WHERE   (Office IS NOT NULL AND Office <> '')  and  EmpId=@SapEmpId) and ISNULL(ComID,@ComId)=@ComId
UPDATE d SET d.SalaryLocation = s.OfficeName FROM tblSalaryLocation d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.SalaryLoationId=@Salaryocation AND ISNULL(s.OfficeName,'')<>'' AND d.SalaryLocation<>s.OfficeName


SELECT @SalaryGradeId=SalaryGradeId from tblSalaryGrade Where GradeCode IN (SELECT  SalGrade from  tbl_Sap_EmployeeGeneralInfo WHERE   (SalGrade IS NOT NULL AND SalGrade <> '')  and  EmpId=@SapEmpId)

SELECT @CAT=EmpCategoryId from tblEmpCategory Where  EmpCategoryName IN (SELECT  EmpCat from  tbl_Sap_EmployeeGeneralInfo WHERE  (EmpCat IS NOT NULL AND EmpCat <> '')  and  EmpId=@SapEmpId)


SELECT  @DGs=isnull(DesignationId,0) FROM tblDesignation dg   
WHERE dg.Designation  IN (SELECT DesigId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  (DesigId IS NOT NULL AND DesigId <> '')  and  EmpId=@SapEmpId)   

SELECT  @ReportingId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT ReportId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE (ReportId IS NOT NULL AND ReportId <> '')  and  EmpId=@SapEmpId)   

SELECT  @KPIApproveId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT kpiApprId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE (kpiApprId IS NOT NULL AND kpiApprId <> '')  and  EmpId=@SapEmpId)  

SELECT  @PreEmpId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT e.PreviousEmpCode
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  (PreviousEmpCode IS NOT NULL AND PreviousEmpCode <> '')  and  EmpId=@SapEmpId)  




SELECT @PlaceId=JobLocationID from tblJobLocation Where  Location IN (SELECT  place from  tbl_Sap_EmployeeGeneralInfo WHERE  (place IS NOT NULL AND place <> '')  and  EmpId=@SapEmpId)

-- SAP code that maps to nothing in HRIS: hold the row (retried hourly by SAP_RetryHold) instead of inserting NULLs
DECLARE @HoldMsg nvarchar(max) = '', @WarnMsg nvarchar(max) = ''
SELECT @HoldMsg = @HoldMsg
  + CASE WHEN ISNULL(CompCode,'')<>'' AND @ComId IS NULL THEN 'CompCode ' + CompCode + ' not in tblCompanyInfo; ' ELSE '' END
  + CASE WHEN ISNULL(DivId,'')<>'' AND ISNULL(@DIV,0)=0 THEN 'DivId ' + DivId + ' not in tblDivision; ' ELSE '' END
  + CASE WHEN ISNULL(DeptId,'')<>'' AND ISNULL(@Dept,0)=0 THEN 'DeptId ' + DeptId + ' not in tblDepartment; ' ELSE '' END
  + CASE WHEN ISNULL(SectionId,'')<>'' AND ISNULL(@SectionId,0)=0 THEN 'SectionId ' + SectionId + ' not in tblSection; ' ELSE '' END
  + CASE WHEN ISNULL(SalGrade,'')<>'' AND ISNULL(@SalaryGradeId,0)=0 THEN 'SalGrade ' + SalGrade + ' not in tblSalaryGrade; ' ELSE '' END
  + CASE WHEN ISNULL(EmpTypeId,'')<>'' AND @empTypeId IS NULL THEN 'EmpTypeId ' + EmpTypeId + ' not in tblEmployeeType; ' ELSE '' END
  + CASE WHEN ISNULL(EmpCat,'')<>'' AND ISNULL(@CAT,0)=0 THEN 'EmpCat ' + EmpCat + ' not in tblEmpCategory; ' ELSE '' END,
  @WarnMsg = @WarnMsg
  + CASE WHEN ISNULL(ReportId,'')<>'' AND ISNULL(@ReportingId,0)=0 THEN 'ReportId ' + ReportId + ' not in tblEmpGeneralInfo (no reporting manager set); ' ELSE '' END
  + CASE WHEN ISNULL(kpiApprId,'')<>'' AND ISNULL(@KPIApproveId,0)=0 THEN 'kpiApprId ' + kpiApprId + ' not in tblEmpGeneralInfo (no KPI approver set); ' ELSE '' END
FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
IF @HoldMsg <> ''
BEGIN
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Hold' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Insert', 'Hold', @HoldMsg
    RETURN
END
BEGIN TRY
BEGIN TRAN
if(@DGs=0)
begin
declare @DesigName nvarchar(max)
SELECT @DesigName=DesigId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE     EmpId=@SapEmpId  and (DesigId IS NOT NULL AND DesigId <> '')
SELECT TOP 1 @DGs=DesignationId FROM tblDesignation WHERE LTRIM(RTRIM(Designation))=LTRIM(RTRIM(@DesigName)) ORDER BY CASE WHEN CompanyId=@ComId THEN 0 ELSE 1 END, DesignationId
if ISNULL(LTRIM(RTRIM(@DesigName)),'')<>'' AND ISNULL(@DGs,0)=0
begin
INSERT INTO [dbo].[tblDesignation]
           ([SalaryGradeId]
           ,[Designation]
           ,[Description]
           ,[Remarks]
           ,[IsActive]
          
           ,[EntryDate]
           
           ,[CompanyId])
     VALUES
           (@SalaryGradeId
           ,@DesigName
           ,@DesigName
           ,'SAP'
           ,1
           
           ,GETDATE()
          
           ,@ComId)

		   select @DGs =SCOPE_IDENTITY()
end
end

--if(@DIV =0)
--begin


--declare @DivName nvarchar(max), @DivSAP_Code nvarchar(max)
--SELECT @DivName=DivName, @DivSAP_Code=DivId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblDivision]
--           ([CompanyId]
--           ,[DivisionName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
        
--           ,[EntryDate]
           
--           ,[SAP_Code])
--     VALUES
--           (@ComId
--           ,@DivName
--           ,LEFT(@DivName, 3)
--           ,1
--           ,@DivName
--           ,'Sap'
         
--           ,GETDATE()
            
--           ,@DivSAP_Code)


--		   select @DIV =SCOPE_IDENTITY()



--		   INSERT INTO [dbo].[tblDivisionWing]
--           ([DivisionId]
--           ,[CompanyId]
--           ,[DivisionWingName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
           
--           ,[EntryDate]
       
--           ,[Invisible]
--           ,[Root]
--           ,[IsActiveHK])
--     VALUES
--           (@DIV
--           ,@ComId
--           ,@DivName
--           ,LEFT(@DivName, 3)
--           ,1
--           ,@DivName
--           ,'sap'
           
--           ,getdate()
           
--           ,1
--           ,'Division'
--           ,1)
--		select   @DIVWingId=SCOPE_IDENTITY()
--end
 
 
--if(@Dept =0)
--begin


--declare @DeptName nvarchar(max), @DeptSAP_Code nvarchar(max)
--SELECT @DeptName=DepartName, @DeptSAP_Code=DeptId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblDepartment]
--           ([CompanyId]
--           ,[DivisionWId]
--           ,[DepartmentName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
            
--           ,[EntryDate]
           
--           ,[Invisible]
--           ,[Root]
--           ,SAP_Code)
--     VALUES
--           (@ComId
--           ,@DIVWingId
--           ,@DeptName
--         ,LEFT(@DeptName, 3)
--           ,1
--           ,@DeptName
--           ,'sap'
           
--           ,GETDATE()
          
--           ,0
--           ,'Division'
--           ,@DeptSAP_Code)
--		select   @Dept=SCOPE_IDENTITY()
--end


 
-- if(@SectionId =0)
--begin


--declare @SecName nvarchar(max), @SecSAP_Code nvarchar(max)
--SELECT @SecName=SectionName, @SecSAP_Code=SectionId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblSection]
--           ([DepartmentId]
--           ,[SectionName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
         
--           ,[EntryDate]
            
--           ,[CompanyId]
           
--           ,[Root]
--           ,[Sec_SAPCode])
--     VALUES
--           (@Dept
--           ,@SecName
--          ,LEFT(@SecName, 3)
--           ,1
--           ,@SecName
--          ,'sap'
        
--           ,GETDATE()
          
--           ,@ComId
          
--           , 'Department'
--           ,@SecSAP_Code)
--		select   @SectionId=SCOPE_IDENTITY()
--end


 
 if(@Salaryocation =0)
begin


declare @OffName nvarchar(max), @OffSAP_Code nvarchar(max)
SELECT @OffSAP_Code=Office, @OffName=OfficeName
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE     EmpId=@SapEmpId  and (OfficeName IS NOT NULL AND OfficeName <> '')
 SELECT TOP 1 @Salaryocation=SalaryLoationId FROM tblSalaryLocation WHERE LTRIM(RTRIM(JoinIdSalaryLocation))=LTRIM(RTRIM(@OffSAP_Code)) AND ISNULL(ComID,@ComId)=@ComId ORDER BY SalaryLoationId
 if(ISNULL(LTRIM(RTRIM(@OffName)),'')<>'' AND ISNULL(@Salaryocation,0)=0)
 begin
 INSERT INTO [dbo].[tblSalaryLocation]
           ([SalaryLocation]
           ,[IsActive]
           ,[Description]
           ,[Remarks]
         
           ,[EntryDate]
          
           ,[JoinIdSalaryLocation],ComID)
     VALUES
           (@OffName
           ,1
           ,@OffName
           ,'sap'
          
           ,GETDATE()
          
           ,@OffSAP_Code,@ComId)
 select   @Salaryocation=SCOPE_IDENTITY()
end
end

 

if(@PlaceId=0)
begin
declare @PlaceName nvarchar(max)
SELECT @PlaceName=place
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE     EmpId=@SapEmpId  and (place IS NOT NULL AND place <> '')
 SELECT TOP 1 @PlaceId=JobLocationID FROM tblJobLocation WHERE LTRIM(RTRIM(Location))=LTRIM(RTRIM(@PlaceName)) ORDER BY CASE WHEN SalaryLoationId=@Salaryocation THEN 0 ELSE 1 END, JobLocationID
 if(ISNULL(LTRIM(RTRIM(@PlaceName)),'')<>'' AND ISNULL(@PlaceId,0)=0)
 begin
INSERT INTO [dbo].[tblJobLocation]
           ([SalaryLoationId]
           ,[Code]
           ,[Location]
           
           ,[IsActive]
           ,[Description]
           ,[Remarks]
          
           ,[EntryDate]
           )
     VALUES
           (@Salaryocation
           ,(select max(JobLocationID)+1001 from tblJobLocation)
           ,@PlaceName
           
           ,1
           ,@PlaceName
           , 'sap'
          
           ,GETDATE()
           )

		   select @PlaceId =SCOPE_IDENTITY()
end
end


 if(@SalaryGradeId =0)
begin


declare @SalGrade nvarchar(max) 
SELECT  @SalGrade=SalGrade
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE     EmpId=@SapEmpId  and (SalGrade IS NOT NULL AND SalGrade <> '')

--if(@SalGrade<>'')
-- begin
--INSERT INTO [dbo].[tblSalaryGrade]
--           ([EmpCategoryId]
--           ,[DesignationTypeId]
--           ,[GradeCode]
         
--           ,[Description]
--           ,[IsActive]
--           ,[Remarks]
          
--           ,[EntryDate]
--            )
--     VALUES
--           (@CAT
--           ,1
--           ,@SalGrade
          
--           ,@SalGrade
--           ,1
--         , 'sap'
         
--           ,GETDATE()
--            )
-- select   @SalaryGradeId=SCOPE_IDENTITY()
--end
end
declare @salstepSAP nvarchar(max)
 SELECT  @salstepSAP= salstep from  tbl_Sap_EmployeeGeneralInfo WHERE     EmpId=@SapEmpId  and (salstep IS NOT NULL AND salstep <> '')

 if(@salstepSAP='01')
 begin
set  @salstepSAP='1'
 end
 if(@salstepSAP='02')
 begin
set  @salstepSAP='2'
 end

  if(@salstepSAP='03')
 begin
set  @salstepSAP='3'
 end

  if(@salstepSAP='04')
 begin
set  @salstepSAP='4'
 end

 
  if(@salstepSAP='05')
 begin
set  @salstepSAP='5'
 end
   if(@salstepSAP='06')
 begin
set  @salstepSAP='6'
 end

    if(@salstepSAP='07')
 begin
set  @salstepSAP='7'
 end

     if(@salstepSAP='08')
 begin
set  @salstepSAP='8'
 end
   if(@salstepSAP='09')
 begin
set  @salstepSAP='9'
 end

SELECT @SalaryStepId=SalaryStepId from tblSalaryStep Where LTRIM(RTRIM(SUBSTRING(SalaryStepName, CHARINDEX('-', SalaryStepName) + 1, LEN(SalaryStepName)))) IN (@salstepSAP) and SalaryGradeId =@SalaryGradeId
if(@SalaryStepId =0)
begin


declare @SalStep nvarchar(max) 
SELECT  @SalStep=SalStep
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE     EmpId=@SapEmpId   and (SalStep IS NOT NULL AND SalStep <> '')
--if(@SalStep <>'')
--INSERT INTO [dbo].[tblSalaryStep]
--           ([BasicAmount]
--           ,[GrossAmount]
--           ,[SalaryGradeId]
--           ,   [SalaryStepName] 
--           ,[Description]
--           ,[Remarks]
--           ,[IsActive]
         
--           ,[EntryDate]
--          )
--     VALUES
--           (0
--           ,0
--           ,@SalaryGradeId
--           ,'STEP-'+@SalStep
--           ,'STEP-'+@SalStep
--          , 'sap', 1
            
--           ,GETDATE()
--          )
-- select   @SalaryStepId=SCOPE_IDENTITY()
end

INSERT INTO [dbo].[tblEmpGeneralInfo]
           (
		    [CompanyId]
           ,[EmpMasterCode]
           ,[EmpName]
		   ,[DateOfBirth]
           ,[DivisionId]
           ,[DivisionWId]
           ,[DepartmentId]
		   --,[DesignationId]
		   --,[SectionId]
		   ,[EmpTypeId]
		   ,[EmpCategoryId]     
           ,[FatherName]
		   ,[FatherDOB]
		   ,[MotherName]
		   ,[MotherDOB]
           ,[OfficialMobile]
		   ,[OfficialEmail]
		    ,[JobLocationId]
		   ,[SalaryLoationId]
		   ,[SalaryGradeId]
		    ,[SalaryStepId]
		   ,[ReportingEmpId]
		   ,[IsSpTransfer]
          
           ,[EntryDate], DesignationId,  SectionId, ReferenceID, EmployeeStatus, IsActive, ActionStatus,  gender, DateOfJoin
)
SELECT 
       @ComId 
      ,[Pernr]
      ,[Name]
      ,null
      ,@DIV,
	  @DIVWingId
      ,@Dept
      --,[DesigId]
	  --,[SectionId]
      ,@empTypeId
      ,@CAT
      ,[FName]
      ,TRY_CONVERT(date,NULLIF([FDob],''))
      ,[MName]
      ,TRY_CONVERT(date,NULLIF([MDob],''))
      ,[Mobile]
      ,[Email]
      ,@PlaceId
      ,@Salaryocation
      ,@SalaryGradeId
      ,@SalaryStepId
      ,@ReportingId
      ,@isSep
	   
	  ,GETDATE() , @DGs,@SectionId, @PreEmpId,'Active' , 1, 'Accepted',@gender,@Doj
  FROM [dbo].[tbl_Sap_EmployeeGeneralInfo] WHERE     EmpId=@SapEmpId

DECLARE @EmpInfoId  int
   select @EmpInfoId =SCOPE_IDENTITY()

    -- SAP project: matched by 'SAP-<code>' in tblProjectSetup.Remarks (per company); setup row is created when missing
    DECLARE @SapProjCode INT = NULL, @SapProjName NVARCHAR(MAX) = NULL, @HrisProjectId INT = NULL
    SELECT @SapProjCode = TRY_CONVERT(INT, NULLIF(LTRIM(RTRIM(ProjectId)),'')), @SapProjName = NULLIF(LTRIM(RTRIM(Project)),'')
    FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
    IF ISNULL(@SapProjCode,0) > 0 AND @EmpInfoId IS NOT NULL
    BEGIN
        SELECT TOP 1 @HrisProjectId = ProjectId FROM tblProjectSetup
        WHERE Remarks = 'SAP-' + CAST(@SapProjCode AS VARCHAR(10)) AND ISNULL(CompanyId,0) = ISNULL(@ComId,0) ORDER BY ProjectId
        IF @HrisProjectId IS NULL
        BEGIN
            INSERT INTO tblProjectSetup (CompanyId, ProjectName, ProjectDescription, Remarks, EntryBy, EntryDate, IsActive)
            VALUES (@ComId, ISNULL(@SapProjName, 'SAP Project ' + CAST(@SapProjCode AS VARCHAR(10))), ISNULL(@SapProjName, 'SAP Project ' + CAST(@SapProjCode AS VARCHAR(10))),
                    'SAP-' + CAST(@SapProjCode AS VARCHAR(10)), 'sap', GETDATE(), 1)
            SET @HrisProjectId = SCOPE_IDENTITY()
        END
        UPDATE tblEmpGeneralInfo SET ProjectID = @HrisProjectId WHERE EmpInfoId = @EmpInfoId
    END
--Select @EmpInfoId=MAX(EmpInfoId) from tblEmpGeneralInfo

if(@isSep=1)
begin

UPDATE tblEmpGeneralInfo SET IsActive=0 , IsSpTransfer=0, EmployeeStatus='InActive', InactiveReason='Company To Company Transfer', UpdateDate=GETDATE()  WHERE EmpInfoId=@PreEmpId
-- Get Max EmpInfoId From  tblEmpGeneralInfo
  
   
 UPDATE tblEmpGeneralInfo SET  SMCOldCode=@PreviousEmpCode, IsSpTransfer=1  WHERE EmpInfoId=@EmpInfoId


 if(@PreEmpId is null )
 begin
 set @PreEmpId= @EmpInfoId
 end

    declare @PreComId int =0
    declare @IsSMCRecordView bit =0
    declare @IsELRecordView bit =0
    declare @IsBothRecordView bit =0


		  
		   if(@ComId=1)
 begin
 set @PreComId=2
 set @IsELRecordView=1
		   end
		   else
		    begin
 set @PreComId=1
 set @IsSMCRecordView=1
		   end
 INSERT INTO [dbo].[tblEmpSpecialTransfer]
           ([EmpTransferAndRedesignationId]
           ,[SpecialTransfer]
           ,[RegularTransfer]
           ,[FullTransfer]
           ,[SalaryTransfer]
           ,[OnlyView]
           ,[EditView],RecordUpdateTypeSalaryTransfer,EmployeeId,NewEmployeeId,OnlyViewComId,EditViewComId,IsSMCRecordView,IsELRecordView,IsBothRecordView)
     VALUES
           (0 
           ,0 
           ,0 
           ,1 
           ,0 
           ,1
           ,1,1,@PreEmpId,@EmpInfoId,0,1 ,@IsSMCRecordView,@IsELRecordView,@IsBothRecordView)      

		


		   INSERT INTO [dbo].[tblEmpAllRefference]
           ([EmployeeId]
           ,[RefferenceEmpId],ShowCompany)
     VALUES
           (@EmpInfoId 
           ,@PreEmpId,@PreComId)



 
 if(ISNULL(@PreEmpId,0)>0)
 BEGIN
IF(ISNULL(@PreEmpId,0) <> ISNULL(@EmpInfoId,0))
BEGIN
 

Update tblCommiteeSetupDetails SET EmpInfoId=@EmpInfoId   WHERE EmpInfoId=@PreEmpId

Update tbl_ReimbursmentFormMaster_HealthCare SET EmpInfoId=@EmpInfoId ,  EmpMasterCode=(SELECT EmpMasterCode FROM tblEmpGeneralInfo WHERE  EmpInfoId= @EmpInfoId)  Where EmpInfoId= @PreEmpId
END
END




end
if(@KPIApproveId<>0)
begin
INSERT INTO [dbo].[tblSupevisorMenuApproval]
           ([CompanyId]
           ,[EmpInfoId]
           ,[FromEmpInfoId]
           
           ,[EntryDate],IsAllEmployee
          )
     VALUES
           (@ComId
           ,@KPIApproveId
           ,@EmpInfoId
         
           ,GETDATE()
           
           ,1
           )


end


 --Depart of Father monther start
 
   DECLARE @FDOD NVARCHAR(MAX)='', @MDOD NVARCHAR(MAX)='', @FName NVARCHAR(MAX)='', @MName NVARCHAR(MAX)='',@FDType NVARCHAR(MAX)='',@MDType NVARCHAR(MAX)=''

   SELECT  @FDOD=FDod,@MDOD=MDod, @FName=FName, @MName=MName, @FDType= FDType, @MDType= MDType FROM tbl_Sap_EmployeeGeneralInfo WHERE     EmpId=@SapEmpId
   if(@FDType='Yes')
     BEGIN
   IF(@FDOD <>'' OR @FDOD !='--')
   BEGIN
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
        (@EmpInfoId
         ,'Father'
         ,@FName
         ,TRY_CONVERT(date,NULLIF(@FDOD,''))
         )
   END
   END
    if(@MDType='Yes')
     BEGIN
      IF(@MDOD IS NOT NULL OR @MDOD !='--')
   BEGIN
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
        (@EmpInfoId
         ,'Mother'
         ,@MName
         ,TRY_CONVERT(date,NULLIF(@MDOD,''))
         )
   END
   END

 --END Depart
 
 --Children Insert Start
DECLARE @CNo varchar(20),@CName nvarchar(MAX),@CDob nvarchar(max),@CGen nvarchar(max),@CDod nvarchar(max),@CDType nvarchar(max) 

DECLARE emp_cursor CURSOR LOCAL FOR

SELECT CNo,CName,CDob,CGen,CDod,CDType FROM tbl_SAP_Child WHERE EmpId IN (SELECT EmpId FROM tbl_Sap_EmployeeGeneralInfo WHERE     EmpId=@SapEmpId)
order by CNo asc
OPEN emp_cursor
FETCH NEXT FROM emp_cursor
INTO @CNo,@CName,@CDob,@CGen,@CDod,@CDType
WHILE @@FETCH_STATUS = 0
BEGIN

if(@CDType='Yes')
   BEGIN
   IF(@CDod IS NOT NULL OR @CDod !='--')
   BEGIN
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
           (@EmpInfoId
           ,'Children'
           ,@CName
           ,TRY_CONVERT(date,NULLIF(@CDod,''))
         )
   END     
   END     

   if(@CNo<>'' AND ISNULL(@CDType,'')<>'Yes')
   begin
    INSERT INTO [dbo].[tblEmpChildren]
           ([EmpInfoId]
           ,[ChildrenName]
           ,[ChildrenGender]
           , [ChildrenDOB]
           ,[IsActive]
           ,[cNo])
     VALUES
           (@EmpInfoId
           ,@CName
           ,@CGen
           , TRY_CONVERT(date,NULLIF(@CDob,''))
           ,1
           ,@CNo) 
		   ENd
    FETCH NEXT FROM emp_cursor
INTO @CNo,@CName,@CDob,@CGen,@CDod,@CDType
END
CLOSE emp_cursor;
DEALLOCATE emp_cursor;
--Children Insert End


--Spouse Insert Start
DECLARE @SNo varchar(20),@SName nvarchar(MAX),@SDob nvarchar(max),@SDod nvarchar(max),@SDType nvarchar(max)
DECLARE emp_cursor_ CURSOR LOCAL FOR
SELECT SNo,SName,SDob,SDod,SDType FROM tbl_SAP_Spouse WHERE EmpId=@SapEmpId ORDER BY SNo
OPEN emp_cursor_
FETCH NEXT FROM emp_cursor_ INTO @SNo,@SName,@SDob,@SDod,@SDType
WHILE @@FETCH_STATUS = 0
BEGIN
   IF ISNULL(LTRIM(RTRIM(@SName)),'') <> ''
   BEGIN
      SET @SName = LTRIM(RTRIM(@SName))
      IF EXISTS (SELECT 1 FROM tblSpouse WHERE EmpInfoId=@EmpInfoId AND ISNULL(SNo,'')=ISNULL(@SNo,''))
         UPDATE tblSpouse SET SName=@SName, SDob=TRY_CONVERT(datetime,@SDob), SDod=TRY_CONVERT(datetime,@SDod), SDType=@SDType, IsActive=1, UpdateDate=GETDATE()
         WHERE EmpInfoId=@EmpInfoId AND ISNULL(SNo,'')=ISNULL(@SNo,'')
      ELSE
         INSERT INTO tblSpouse (SNo,SName,SDob,SDod,SDType,EmpInfoId,IsActive,EntryDate)
         VALUES (@SNo,@SName,TRY_CONVERT(datetime,@SDob),TRY_CONVERT(datetime,@SDod),@SDType,@EmpInfoId,1,GETDATE())

      -- first spouse mirrored to tblEmpGeneralInfo for existing screens/reports
      IF (@SNo='01')
         UPDATE tblEmpGeneralInfo SET SpouseName=@SName, SpouseDateOfBirth=TRY_CONVERT(date,@SDob) WHERE EmpInfoId=@EmpInfoId

      IF (@SDType='Yes' AND NOT EXISTS (SELECT 1 FROM tblDepartedInfo WHERE EmpInfoId=@EmpInfoId AND Relative='Spouse' AND Name=@SName))
         INSERT INTO tblDepartedInfo (EmpInfoId,Relative,Name,DeathofDate) VALUES (@EmpInfoId,'Spouse',@SName,TRY_CONVERT(date,@SDod))
   END
   FETCH NEXT FROM emp_cursor_ INTO @SNo,@SName,@SDob,@SDod,@SDType
END
CLOSE emp_cursor_;
DEALLOCATE emp_cursor_;
--Children Insert End



UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Approved' WHERE EmpId=@SapEmpId
IF @WarnMsg <> '' EXEC dbo.sp_SAP_Log @SapEmpId, 'Insert', 'Warning', @WarnMsg
COMMIT TRAN
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN
    DECLARE @ErrMsg nvarchar(max) = ERROR_MESSAGE() + ' (line ' + CAST(ERROR_LINE() AS varchar(10)) + ')'
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Error' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Insert', 'Error', @ErrMsg
END CATCH



END
END
END
GO
-- ---------------------------------------------------------------- sp_Update_EmployeeInformationSap_To_System
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Update_EmployeeInformationSap_To_System', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Update_EmployeeInformationSap_To_System] AS RETURN 0;');
GO
ALTER PROCEDURE [dbo].[sp_Update_EmployeeInformationSap_To_System]       
	   @Pernr  nvarchar(max)=NULL,
	   @ServerDate  date=NULL
	   --@Action   nvarchar(max)=NULL,
	   --@EntryBy  nvarchar(max)=NULL    		  
AS
BEGIN
IF EXISTS(SELECT  EmpMasterCode from  tblEmpGeneralInfo WHERE LTRIM(Rtrim(EmpMasterCode))=LTRIM(Rtrim(@Pernr))   )
BEGIN 

IF EXISTS(SELECT  Pernr from  tbl_Sap_EmployeeGeneralInfo WHERE Pernr=@Pernr   AND Action   not in ('DS', 'SR') AND   Status!='Approved'   and convert(date,ServerDateTime) = convert(date,@ServerDate))
BEGIN 

DECLARE @EmpId INT = NULL
DECLARE @ComId INT = null
DECLARE @SapEmpId INT = NULL
DECLARE @DIV INT = 0
DECLARE @DIVWingId INT = 0
DECLARE @SectionId  INT = 0
DECLARE @DGs INT = 0
DECLARE @Dept INT = 0
DECLARE @empTypeId INT = null
DECLARE @Salaryocation INT =0
DECLARE @PlaceId INT =0
DECLARE @ReportingId INT =0
DECLARE @KPIApproveId INT =0
DECLARE @PreEmpId INT =0


DECLARE @SalaryGradeId INT= 0
DECLARE @SalaryStepId INT= 0
DECLARE @CAT INT= 0
DECLARE @EmpName nvarchar(max) = null
DECLARE @gender nvarchar(max) = null
DECLARE @Email nvarchar(max) = null
DECLARE @FName_ nvarchar(max) = null
DECLARE @MName_ nvarchar(max) = null
DECLARE @isSep bit = null
DECLARE @Doj date = null
DECLARE @FDob_ date = null
DECLARE @MDob_ date = null
DECLARE @PreviousEmpCode nvarchar(max) = null
DECLARE @Mobile nvarchar(max) = null



select top 1 @SapEmpId=EmpId from  tbl_Sap_EmployeeGeneralInfo  WHERE Pernr=@Pernr  and convert(date,ServerDateTime) = convert(date,@ServerDate)  AND Status='1' AND Action not in ('DS','SR') order by EmpId asc
IF @SapEmpId IS NULL RETURN

SELECT @ComId=CompanyId from tblCompanyInfo Where SAP_ComCode IN (SELECT  CompCode from  tbl_Sap_EmployeeGeneralInfo WHERE    (CompCode IS NOT NULL AND CompCode <> '') and   EmpId=@SapEmpId)

SELECT @PreviousEmpCode=PreviousEmpCode
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE       EmpId=@SapEmpId

SELECT @DIV=DivisionId from tblDivision Where SAP_Code IN (SELECT   DivId from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId and (DivId IS NOT NULL AND DivId <> ''))
UPDATE d SET d.DivisionName = s.DivName FROM tblDivision d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.DivisionId=@DIV AND ISNULL(s.DivName,'')<>'' AND d.DivisionName<>s.DivName
SELECT @Dept=DepartmentId from tblDepartment Where SAP_Code IN (SELECT     DeptId from  tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId and (DeptId IS NOT NULL AND DeptId <> ''))
UPDATE d SET d.DepartmentName = s.DepartName FROM tblDepartment d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.DepartmentId=@Dept AND ISNULL(s.DepartName,'')<>'' AND d.DepartmentName<>s.DepartName
SELECT @SectionId = SectionId from tblSection Where Sec_SAPCode IN (SELECT     SectionId from  tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId and (SectionId IS NOT NULL AND SectionId <> ''))
UPDATE d SET d.SectionName = s.SectionName FROM tblSection d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.SectionId=@SectionId AND ISNULL(s.SectionName,'')<>'' AND d.SectionName<>s.SectionName



 SELECT  @SalaryGradeId=SalaryGradeId from tblSalaryGrade Where GradeCode IN (SELECT     SalGrade from  tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId  and (SalGrade IS NOT NULL AND SalGrade <> ''))
 SELECT  @CAT=EmpCategoryId from tblEmpCategory Where  EmpCategoryName IN (SELECT     EmpCat from  tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId  and (EmpCat IS NOT NULL AND EmpCat <> ''))
 SELECT  @DGs=DesignationId FROM tblDesignation dg   
WHERE dg.Designation  IN (SELECT    DesigId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId  and (DesigId IS NOT NULL AND DesigId <> ''))   
 SELECT  @ReportingId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT    ReportId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId  and (ReportId IS NOT NULL AND ReportId <> ''))   
 SELECT  @KPIApproveId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT    kpiApprId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId   and (kpiApprId IS NOT NULL AND kpiApprId <> ''))  
 SELECT  @PreEmpId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT    e.PreviousEmpCode
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId  and (PreviousEmpCode IS NOT NULL AND PreviousEmpCode <> ''))  
SELECT @EmpId=EmpInfoId from tblEmpGeneralInfo   WHERE EmpMasterCode=@Pernr
 SELECT @PlaceId=JobLocationID from tblJobLocation Where  Location IN (SELECT    Place from   tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId   and (Place IS NOT NULL AND Place <> ''))



 SELECT @empTypeId=EmpTypeId from tblEmployeeType Where EmpTypeSAP_Code IN (SELECT  EmpTypeId from  tbl_Sap_EmployeeGeneralInfo WHERE  (EmpTypeId IS NOT NULL AND EmpTypeId <> '')  and  EmpId=@SapEmpId)


 if(@ComId is null)
begin

select @ComId=CompanyId from tblEmpGeneralInfo where EmpInfoId=@EmpId
end

SELECT @Salaryocation=SalaryLoationId from tblSalaryLocation Where JoinIdSalaryLocation IN (SELECT     Office from  tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId  and (Office IS NOT NULL AND Office <> '')) and ISNULL(ComID,@ComId)=@ComId
UPDATE d SET d.SalaryLocation = s.OfficeName FROM tblSalaryLocation d JOIN tbl_Sap_EmployeeGeneralInfo s ON s.EmpId=@SapEmpId WHERE d.SalaryLoationId=@Salaryocation AND ISNULL(s.OfficeName,'')<>'' AND d.SalaryLocation<>s.OfficeName
 SELECT @gender=gender   from  tbl_Sap_EmployeeGeneralInfo WHERE  (gender IS NOT NULL AND gender <> '') and EmpId=@SapEmpId

  SELECT @Email= Email   from  tbl_Sap_EmployeeGeneralInfo WHERE  (Email IS NOT NULL AND Email <> '') and EmpId=@SapEmpId
 
 SELECT @Mobile=Mobile   from  tbl_Sap_EmployeeGeneralInfo WHERE  (Mobile IS NOT NULL AND Mobile <> '') and EmpId=@SapEmpId

  SELECT @FName_= FName   from  tbl_Sap_EmployeeGeneralInfo WHERE  ( FName IS NOT NULL AND  FName <> '') and EmpId=@SapEmpId

    SELECT @MName_=  MName   from  tbl_Sap_EmployeeGeneralInfo WHERE  ( MName IS NOT NULL AND  MName <> '') and EmpId=@SapEmpId
  
 
 SELECT @EmpName=c.Name   from  tbl_Sap_EmployeeGeneralInfo c WHERE  (Name IS NOT NULL AND Name <> '') and EmpId=@SapEmpId
BEGIN TRY
   
    SELECT @isSep = ISNULL(IsSpTransfer, 0)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE (IsSpTransfer IS NOT NULL AND IsSpTransfer <> '')  and EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH


BEGIN TRY
   
    SELECT @Doj = ISNULL(Doj, null)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE  (Doj IS NOT NULL AND Doj <> '')  and EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH


BEGIN TRY
   
    SELECT @FDob_ = ISNULL(FDob, null)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE  (FDob IS NOT NULL AND FDob <> '')  and EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH

BEGIN TRY
   
    SELECT @MDob_ = ISNULL(MDob, null)
    FROM tbl_Sap_EmployeeGeneralInfo
    WHERE  (MDob IS NOT NULL AND MDob <> '')  and EmpId=@SapEmpId
END TRY
BEGIN CATCH
    -- Handle the error here, you can print a message or take other actions
   
END CATCH



-- SAP code that maps to nothing in HRIS: hold the row (retried hourly by SAP_RetryHold) instead of inserting NULLs
DECLARE @HoldMsg nvarchar(max) = '', @WarnMsg nvarchar(max) = ''
SELECT @HoldMsg = @HoldMsg
  + CASE WHEN ISNULL(CompCode,'')<>'' AND @ComId IS NULL THEN 'CompCode ' + CompCode + ' not in tblCompanyInfo; ' ELSE '' END
  + CASE WHEN ISNULL(DivId,'')<>'' AND ISNULL(@DIV,0)=0 THEN 'DivId ' + DivId + ' not in tblDivision; ' ELSE '' END
  + CASE WHEN ISNULL(DeptId,'')<>'' AND ISNULL(@Dept,0)=0 THEN 'DeptId ' + DeptId + ' not in tblDepartment; ' ELSE '' END
  + CASE WHEN ISNULL(SectionId,'')<>'' AND ISNULL(@SectionId,0)=0 THEN 'SectionId ' + SectionId + ' not in tblSection; ' ELSE '' END
  + CASE WHEN ISNULL(SalGrade,'')<>'' AND ISNULL(@SalaryGradeId,0)=0 THEN 'SalGrade ' + SalGrade + ' not in tblSalaryGrade; ' ELSE '' END
  + CASE WHEN ISNULL(EmpTypeId,'')<>'' AND @empTypeId IS NULL THEN 'EmpTypeId ' + EmpTypeId + ' not in tblEmployeeType; ' ELSE '' END
  + CASE WHEN ISNULL(EmpCat,'')<>'' AND ISNULL(@CAT,0)=0 THEN 'EmpCat ' + EmpCat + ' not in tblEmpCategory; ' ELSE '' END,
  @WarnMsg = @WarnMsg
  + CASE WHEN ISNULL(ReportId,'')<>'' AND ISNULL(@ReportingId,0)=0 THEN 'ReportId ' + ReportId + ' not in tblEmpGeneralInfo (no reporting manager set); ' ELSE '' END
  + CASE WHEN ISNULL(kpiApprId,'')<>'' AND ISNULL(@KPIApproveId,0)=0 THEN 'kpiApprId ' + kpiApprId + ' not in tblEmpGeneralInfo (no KPI approver set); ' ELSE '' END
FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
IF @HoldMsg <> ''
BEGIN
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Hold' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Update', 'Hold', @HoldMsg
    RETURN
END
BEGIN TRY
BEGIN TRAN
if(@DGs=0)
begin
declare @DesigName nvarchar(max)
SELECT @DesigName=DesigId
FROM tbl_Sap_EmployeeGeneralInfo E   where  EmpId=@SapEmpId   and (DesigId IS NOT NULL AND DesigId <> '')
SELECT TOP 1 @DGs=DesignationId FROM tblDesignation WHERE LTRIM(RTRIM(Designation))=LTRIM(RTRIM(@DesigName)) ORDER BY CASE WHEN CompanyId=@ComId THEN 0 ELSE 1 END, DesignationId
if ISNULL(LTRIM(RTRIM(@DesigName)),'')<>'' AND ISNULL(@DGs,0)=0
begin
INSERT INTO [dbo].[tblDesignation]
           ([SalaryGradeId]
           ,[Designation]
           ,[Description]
           ,[Remarks]
           ,[IsActive]
          
           ,[EntryDate]
           
           ,[CompanyId])
     VALUES
           (@SalaryGradeId
           ,@DesigName
           ,@DesigName
           ,'SAP'
           ,1
           
           ,GETDATE()
          
           ,@ComId)

		   select @DGs =SCOPE_IDENTITY()
end
end

--if(@DIV =0)
--begin


--declare @DivName nvarchar(max), @DivSAP_Code nvarchar(max)
--SELECT @DivName=DivName, @DivSAP_Code=DivId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblDivision]
--           ([CompanyId]
--           ,[DivisionName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
        
--           ,[EntryDate]
           
--           ,[SAP_Code])
--     VALUES
--           (@ComId
--           ,@DivName
--           ,LEFT(@DivName, 3)
--           ,1
--           ,@DivName
--           ,'Sap'
         
--           ,GETDATE()
            
--           ,@DivSAP_Code)


--		   select @DIV =SCOPE_IDENTITY()



--		   INSERT INTO [dbo].[tblDivisionWing]
--           ([DivisionId]
--           ,[CompanyId]
--           ,[DivisionWingName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
           
--           ,[EntryDate]
       
--           ,[Invisible]
--           ,[Root]
--           ,[IsActiveHK])
--     VALUES
--           (@DIV
--           ,@ComId
--           ,@DivName
--           ,LEFT(@DivName, 3)
--           ,1
--           ,@DivName
--           ,'sap'
           
--           ,getdate()
           
--           ,1
--           ,'Division'
--           ,1)
--		select   @DIVWingId=SCOPE_IDENTITY()
--end
 
 
--if(@Dept =0)
--begin


--declare @DeptName nvarchar(max), @DeptSAP_Code nvarchar(max)
--SELECT @DeptName=DepartName, @DeptSAP_Code=DeptId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblDepartment]
--           ([CompanyId]
--           ,[DivisionWId]
--           ,[DepartmentName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
            
--           ,[EntryDate]
           
--           ,[Invisible]
--           ,[Root]
--           ,SAP_Code)
--     VALUES
--           (@ComId
--           ,@DIVWingId
--           ,@DeptName
--         ,LEFT(@DeptName, 3)
--           ,1
--           ,@DeptName
--           ,'sap'
           
--           ,GETDATE()
          
--           ,0
--           ,'Division'
--           ,@DeptSAP_Code)
--		select   @Dept=SCOPE_IDENTITY()
--end


 
-- if(@SectionId =0)
--begin


--declare @SecName nvarchar(max), @SecSAP_Code nvarchar(max)
--SELECT @SecName=SectionName, @SecSAP_Code=SectionId
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE Pernr=@Pernr
--INSERT INTO [dbo].[tblSection]
--           ([DepartmentId]
--           ,[SectionName]
--           ,[ShortName]
--           ,[IsActive]
--           ,[Description]
--           ,[Remarks]
         
--           ,[EntryDate]
            
--           ,[CompanyId]
           
--           ,[Root]
--           ,[Sec_SAPCode])
--     VALUES
--           (@Dept
--           ,@SecName
--          ,LEFT(@SecName, 3)
--           ,1
--           ,@SecName
--          ,'sap'
        
--           ,GETDATE()
          
--           ,@ComId
          
--           , 'Department'
--           ,@SecSAP_Code)
--		select   @SectionId=SCOPE_IDENTITY()
--end


 
 if(@Salaryocation =0)
begin


declare @OffName nvarchar(max)='', @OffSAP_Code nvarchar(max)
SELECT @OffSAP_Code=Office, @OffName=OfficeName
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId   and (OfficeName IS NOT NULL AND OfficeName <> '')
 SELECT TOP 1 @Salaryocation=SalaryLoationId FROM tblSalaryLocation WHERE LTRIM(RTRIM(JoinIdSalaryLocation))=LTRIM(RTRIM(@OffSAP_Code)) AND ISNULL(ComID,@ComId)=@ComId ORDER BY SalaryLoationId
 if(ISNULL(LTRIM(RTRIM(@OffName)),'')<>'' AND ISNULL(@Salaryocation,0)=0)
 begin
 INSERT INTO [dbo].[tblSalaryLocation]
           ([SalaryLocation]
           ,[IsActive]
           ,[Description]
           ,[Remarks]
         
           ,[EntryDate]
          
           ,[JoinIdSalaryLocation],ComID)
     VALUES
           (@OffName
           ,1
           ,@OffName
           ,'sap'
          
           ,GETDATE()
          
           ,@OffSAP_Code,@ComId)
 select   @Salaryocation=SCOPE_IDENTITY()
end
end

 

if(@PlaceId=0)
begin
declare @PlaceName nvarchar(max)=''
SELECT @PlaceName=place
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE  EmpId=@SapEmpId  and (place IS NOT NULL AND place <> '')
 SELECT TOP 1 @PlaceId=JobLocationID FROM tblJobLocation WHERE LTRIM(RTRIM(Location))=LTRIM(RTRIM(@PlaceName)) ORDER BY CASE WHEN SalaryLoationId=@Salaryocation THEN 0 ELSE 1 END, JobLocationID
 if(ISNULL(LTRIM(RTRIM(@PlaceName)),'')<>'' AND ISNULL(@PlaceId,0)=0)
 begin
INSERT INTO [dbo].[tblJobLocation]
           ([SalaryLoationId]
           ,[Code]
           ,[Location]
           
           ,[IsActive]
           ,[Description]
           ,[Remarks]
          
           ,[EntryDate]
           )
     VALUES
           (@Salaryocation
           ,(select max(JobLocationID)+1001 from tblJobLocation)
           ,@PlaceName
           
           ,1
           ,@PlaceName
           , 'sap'
          
           ,GETDATE()
           )

		   select @PlaceId =SCOPE_IDENTITY()
end
end


-- if(@SalaryGradeId =0)
--begin


--declare @SalGrade nvarchar(max) =''
--SELECT  @SalGrade=SalGrade
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE   EmpId=@SapEmpId   and (SalGrade IS NOT NULL AND SalGrade <> '')
-- if(@SalGrade<>'')
-- begin
--INSERT INTO [dbo].[tblSalaryGrade]
--           ([EmpCategoryId]
--           ,[DesignationTypeId]
--           ,[GradeCode]
         
--           ,[Description]
--           ,[IsActive]
--           ,[Remarks]
          
--           ,[EntryDate]
--            )
--     VALUES
--           (@CAT
--           ,1
--           ,@SalGrade
          
--           ,@SalGrade
--           ,1
--         , 'sap'
         
--           ,GETDATE()
--            )
-- select   @SalaryGradeId=SCOPE_IDENTITY()
--end
--end

 
declare @salstepSAP nvarchar(max)
 SELECT  @salstepSAP= salstep from  tbl_Sap_EmployeeGeneralInfo WHERE     EmpId=@SapEmpId  and (salstep IS NOT NULL AND salstep <> '')

 if(@salstepSAP='01')
 begin
set  @salstepSAP='1'
 end
 if(@salstepSAP='02')
 begin
set  @salstepSAP='2'
 end

  if(@salstepSAP='03')
 begin
set  @salstepSAP='3'
 end

  if(@salstepSAP='04')
 begin
set  @salstepSAP='4'
 end

 
  if(@salstepSAP='05')
 begin
set  @salstepSAP='5'
 end
   if(@salstepSAP='06')
 begin
set  @salstepSAP='6'
 end

    if(@salstepSAP='07')
 begin
set  @salstepSAP='7'
 end

     if(@salstepSAP='08')
 begin
set  @salstepSAP='8'
 end
   if(@salstepSAP='09')
 begin
set  @salstepSAP='9'
 end

SELECT @SalaryStepId=ISNULL(SalaryStepId,0) from tblSalaryStep Where LTRIM(RTRIM(SUBSTRING(SalaryStepName, CHARINDEX('-', SalaryStepName) + 1, LEN(SalaryStepName)))) IN (@salstepSAP) and SalaryGradeId =@SalaryGradeId and (SalaryStepName IS NOT NULL AND SalaryStepName <> '')
 
--if(@SalaryStepId =0)
--begin


--declare @SalStep nvarchar(max) 
--SELECT  @SalStep=SalStep
--FROM tbl_Sap_EmployeeGeneralInfo E 
--WHERE  EmpId=@SapEmpId

--INSERT INTO [dbo].[tblSalaryStep]
--           ([BasicAmount]
--           ,[GrossAmount]
--           ,[SalaryGradeId]
--           ,   [SalaryStepName] 
--           ,[Description]
--           ,[Remarks]
--           ,[IsActive]
         
--           ,[EntryDate]
--          )
--     VALUES
--           (0
--           ,0
--           ,@SalaryGradeId
--           ,'STEP-'+@SalStep
--           ,'STEP-'+@SalStep
--          , 'sap', 1
            
--           ,GETDATE()
--          )
-- select   @SalaryStepId=SCOPE_IDENTITY()
--end

if(@ComId is not null) begin

  UPDATE tblEmpGeneralInfo
        SET CompanyId = @ComId
             WHERE EmpInfoId = @EmpId
end

if(@empTypeId is not null) begin

  UPDATE tblEmpGeneralInfo
        SET  empTypeId = @empTypeId
             WHERE EmpInfoId = @EmpId
end




if(@Doj is not null) begin

  UPDATE tblEmpGeneralInfo
        SET DateOfJoin = @Doj
             WHERE EmpInfoId = @EmpId
end

if(@FDob_ is not null) begin

  UPDATE tblEmpGeneralInfo
        SET FatherDOB = @FDob_
             WHERE EmpInfoId = @EmpId
end


if(@MDob_ is not null) begin

  UPDATE tblEmpGeneralInfo
        SET MotherDOB = @MDob_
             WHERE EmpInfoId = @EmpId
end


if(@gender is not null) begin

  UPDATE tblEmpGeneralInfo
        SET Gender = @gender
             WHERE EmpInfoId = @EmpId
end

if(@Email is not null) begin

  UPDATE tblEmpGeneralInfo
        SET OfficialEmail = @Email
             WHERE EmpInfoId = @EmpId
end

if(@Mobile is not null) begin

  UPDATE tblEmpGeneralInfo
        SET OfficialMobile = @Mobile
             WHERE EmpInfoId = @EmpId
end
if(@FName_ is not null) begin

  UPDATE tblEmpGeneralInfo
        SET FatherName = @FName_
             WHERE EmpInfoId = @EmpId
end

if(@MName_ is not null) begin

  UPDATE tblEmpGeneralInfo
        SET MotherName = @MName_
             WHERE EmpInfoId = @EmpId
end

if(@EmpName is not null) begin

  UPDATE tblEmpGeneralInfo
        SET  EmpName = @EmpName
             WHERE EmpInfoId = @EmpId
end


if(@isSep=1) begin
  UPDATE tblEmpGeneralInfo
        SET IsSpTransfer = 1
             WHERE EmpInfoId = @EmpId

			 UPDATE tblEmpGeneralInfo SET IsActive=0 , IsSpTransfer=0, EmployeeStatus='InActive', InactiveReason='Company To Company Transfer', UpdateDate=GETDATE()  WHERE EmpInfoId=@PreEmpId
-- Get Max EmpInfoId From  tblEmpGeneralInfo
  
   
 UPDATE tblEmpGeneralInfo SET  SMCOldCode=@PreviousEmpCode, IsSpTransfer=1  WHERE EmpInfoId=@EmpId
  if(@PreEmpId is null )
 begin
 set @PreEmpId= @EmpId
 end

  declare @PreComId int =0
    declare @IsSMCRecordView bit =0
    declare @IsELRecordView bit =0
    declare @IsBothRecordView bit =0


		  
		   if(@ComId=1)
 begin
 set @PreComId=2
 set @IsELRecordView=1
		   end
		   else
		    begin
 set @PreComId=1
 set @IsSMCRecordView=1
		   end
 INSERT INTO [dbo].[tblEmpSpecialTransfer]
           ([EmpTransferAndRedesignationId]
           ,[SpecialTransfer]
           ,[RegularTransfer]
           ,[FullTransfer]
           ,[SalaryTransfer]
           ,[OnlyView]
           ,[EditView],RecordUpdateTypeSalaryTransfer,EmployeeId,NewEmployeeId,OnlyViewComId,EditViewComId,IsSMCRecordView,IsELRecordView,IsBothRecordView)
     VALUES
           (0 
           ,0 
           ,0 
           ,1 
           ,0 
           ,1 
           ,1,1,@PreEmpId,@EmpId,0,1 ,@IsSMCRecordView,@IsELRecordView,@IsBothRecordView)      

		 

		  
		 


		   INSERT INTO [dbo].[tblEmpAllRefference]
           ([EmployeeId]
           ,[RefferenceEmpId],ShowCompany)
     VALUES
           (@EmpId 
           ,@PreEmpId,@PreComId)


		   
 
 if(ISNULL(@PreEmpId,0)>0)
 BEGIN
IF(ISNULL(@PreEmpId,0) <> ISNULL(@EmpId,0))
BEGIN
 

Update tblCommiteeSetupDetails SET EmpInfoId=@EmpId   WHERE EmpInfoId=@PreEmpId

Update tbl_ReimbursmentFormMaster_HealthCare SET EmpInfoId=@EmpId ,  EmpMasterCode=(SELECT EmpMasterCode FROM tblEmpGeneralInfo WHERE  EmpInfoId= @EmpId)  Where EmpInfoId= @PreEmpId
END
END





end


  IF @DIV <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET DivisionId = @DIV
             WHERE EmpInfoId = @EmpId
    END

    IF @Dept <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET DepartmentId = @Dept
        WHERE EmpInfoId = @EmpId
    END

    -- Repeat this pattern for other columns
    IF @Salaryocation <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET SalaryLoationId = @Salaryocation
           WHERE EmpInfoId = @EmpId
    END

    IF @PlaceId <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET JobLocationId = @PlaceId
             WHERE EmpInfoId = @EmpId
    END

    -- Repeat this pattern for the remaining columns

    IF @SalaryGradeId <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET SalaryGradeId = @SalaryGradeId
             WHERE EmpInfoId = @EmpId
    END

    -- SAP salary step: resolved against the grade in this row, else the employee's current grade
    IF ISNULL(@SalaryStepId,0) = 0 AND ISNULL(@salstepSAP,'') <> ''
        SELECT @SalaryStepId = s.SalaryStepId
        FROM tblSalaryStep s JOIN tblEmpGeneralInfo e ON e.SalaryGradeId = s.SalaryGradeId
        WHERE e.EmpInfoId = @EmpId
          AND LTRIM(RTRIM(SUBSTRING(s.SalaryStepName, CHARINDEX('-', s.SalaryStepName) + 1, LEN(s.SalaryStepName)))) = @salstepSAP

    IF ISNULL(@SalaryStepId,0) <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET SalaryStepId = @SalaryStepId
             WHERE EmpInfoId = @EmpId
    END

    -- SAP project: matched by 'SAP-<code>' in tblProjectSetup.Remarks (per company); setup row is created when missing
    DECLARE @SapProjCode INT = NULL, @SapProjName NVARCHAR(MAX) = NULL, @HrisProjectId INT = NULL
    SELECT @SapProjCode = TRY_CONVERT(INT, NULLIF(LTRIM(RTRIM(ProjectId)),'')), @SapProjName = NULLIF(LTRIM(RTRIM(Project)),'')
    FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
    IF ISNULL(@SapProjCode,0) > 0 AND @EmpId IS NOT NULL
    BEGIN
        SELECT TOP 1 @HrisProjectId = ProjectId FROM tblProjectSetup
        WHERE Remarks = 'SAP-' + CAST(@SapProjCode AS VARCHAR(10)) AND ISNULL(CompanyId,0) = ISNULL(@ComId,0) ORDER BY ProjectId
        IF @HrisProjectId IS NULL
        BEGIN
            INSERT INTO tblProjectSetup (CompanyId, ProjectName, ProjectDescription, Remarks, EntryBy, EntryDate, IsActive)
            VALUES (@ComId, ISNULL(@SapProjName, 'SAP Project ' + CAST(@SapProjCode AS VARCHAR(10))), ISNULL(@SapProjName, 'SAP Project ' + CAST(@SapProjCode AS VARCHAR(10))),
                    'SAP-' + CAST(@SapProjCode AS VARCHAR(10)), 'sap', GETDATE(), 1)
            SET @HrisProjectId = SCOPE_IDENTITY()
        END
        UPDATE tblEmpGeneralInfo SET ProjectID = @HrisProjectId WHERE EmpInfoId = @EmpId
    END

    IF @CAT <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET EmpCategoryId = @CAT
           WHERE EmpInfoId = @EmpId
    END

    IF @DGs <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET DesignationId = @DGs
            WHERE EmpInfoId = @EmpId
    END

    IF @ReportingId <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET ReportingEmpId = @ReportingId
           WHERE EmpInfoId = @EmpId
    END

    IF @KPIApproveId <> 0
    BEGIN



        delete from  tblSupevisorMenuApproval
        where [FromEmpInfoId] = @EmpId
             
			 

			 --select @ComId=CompanyId from tblEmpGeneralInfo where [EmpInfoId]=@EmpId

			 INSERT INTO [dbo].[tblSupevisorMenuApproval]
           ([CompanyId]
           ,[EmpInfoId]
           ,[FromEmpInfoId]
            
           ,[EntryDate],IsAllEmployee
          )
     VALUES
           (@ComId
           ,@KPIApproveId
           ,@EmpId
            
           ,GETDATE()
           
           ,1
           )
    END

    IF @PreEmpId <> 0
    BEGIN
        UPDATE tblEmpGeneralInfo
        SET ReferenceID = @PreEmpId
      WHERE EmpInfoId = @EmpId
    END

		 update    tbl_Sap_EmployeeGeneralInfo  set  Status='Approved' WHERE EmpId= @SapEmpId     
		 
	 --Depart of Father monther start
 
   DECLARE @FDOD NVARCHAR(MAX)='', @MDOD NVARCHAR(MAX)='', @FName NVARCHAR(MAX)='', @MName NVARCHAR(MAX)='',@MDType NVARCHAR(MAX)='',@FDType NVARCHAR(MAX)='' 

   SELECT  @FDOD=FDod,@MDOD=MDod, @FName=FName, @MName=MName, @FDType= FDType, @MDType= MDType FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
    if(@FDType='Yes' AND NOT EXISTS (SELECT 1 FROM tblDepartedInfo WHERE EmpInfoId=@EmpId AND Relative='Father'))
     BEGIN
   IF(@FDOD IS NOT NULL OR @FDOD !='--')
   BEGIN
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
        (@EmpId
         ,'Father'
         ,@FName
         ,TRY_CONVERT(date,NULLIF(@FDOD,''))
         )
   END
   END
    if(@MDType='Yes' AND NOT EXISTS (SELECT 1 FROM tblDepartedInfo WHERE EmpInfoId=@EmpId AND Relative='Mother'))
     BEGIN
      IF(@MDOD IS NOT NULL OR @MDOD !='--')
   BEGIN
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
        (@EmpId
         ,'Mother'
         ,@MName
         ,TRY_CONVERT(date,NULLIF(@MDOD,''))
         )
   END
   END

 --END Depart
 
 --Children Insert Start
DECLARE @CNo varchar(20),@CName nvarchar(MAX),@CDob nvarchar(max),@CGen nvarchar(max),@CDod nvarchar(max),@CDType nvarchar(max) 

DECLARE emp_cursor CURSOR LOCAL FOR

SELECT CNo,CName,CDob,CGen,CDod,CDType FROM tbl_SAP_Child WHERE EmpId IN (SELECT EmpId FROM tbl_Sap_EmployeeGeneralInfo WHERE  EmpId=@SapEmpId)
order by CNo asc
OPEN emp_cursor
FETCH NEXT FROM emp_cursor
INTO @CNo,@CName,@CDob,@CGen,@CDod,@CDType
WHILE @@FETCH_STATUS = 0
BEGIN
if(@CDType='Yes' AND NOT EXISTS (SELECT 1 FROM tblDepartedInfo WHERE EmpInfoId=@EmpId AND Relative='Children' AND Name=@CName))
   BEGIN
   IF(@CDod IS NOT NULL OR @CDod !='--')
   BEGIN

   update    tblEmpChildren set IsActive=0  where [EmpInfoId]=@EmpId and cNo=@CNo
         INSERT INTO [dbo].[tblDepartedInfo]
           ([EmpInfoId]
           ,[Relative]
           ,[Name]
           ,[DeathofDate]
        )
     VALUES
           (@EmpId
           ,'Children'
           ,@CName
           ,TRY_CONVERT(date,NULLIF(@CDod,''))
         )
   END     
   END     


   declare @EmpChildrenId int =0;

   select @EmpChildrenId=EmpChildrenId from  tblEmpChildren    where [EmpInfoId]=@EmpId and cNo=@CNo and  IsActive=1

   if(@EmpChildrenId>0)
   begin

   if(@CName<>'')
   begin
    update    tblEmpChildren set ChildrenName=@CName   where EmpChildrenId=@EmpChildrenId
   end
    if(@CGen<>'')
   begin
    update    tblEmpChildren set ChildrenGender=@CGen    where EmpChildrenId=@EmpChildrenId
   end
   

    if(@CDob<>'')
   begin
    update    tblEmpChildren set ChildrenDOB=@CDob    where EmpChildrenId=@EmpChildrenId
   end

   end
     
	else
   begin

   if(@CNo<>'' AND ISNULL(@CDType,'')<>'Yes')
   begin
    INSERT INTO [dbo].[tblEmpChildren]
           ([EmpInfoId]
           ,[ChildrenName]
           ,[ChildrenGender]
           , [ChildrenDOB]
           ,[IsActive]
           ,[cNo])
     VALUES
           (@EmpId
           ,@CName
           ,@CGen
           , CONVERT(date,@CDob)
           ,1
           ,@CNo) 
		   end
		   end
    FETCH NEXT FROM emp_cursor
INTO @CNo,@CName,@CDob,@CGen,@CDod,@CDType
END
CLOSE emp_cursor;
DEALLOCATE emp_cursor;
--Children Insert End


--Spouse Insert Start
DECLARE @SNo varchar(20),@SName nvarchar(MAX),@SDob nvarchar(max),@SDod nvarchar(max),@SDType nvarchar(max)
DECLARE emp_cursor_ CURSOR LOCAL FOR
SELECT SNo,SName,SDob,SDod,SDType FROM tbl_SAP_Spouse WHERE EmpId=@SapEmpId ORDER BY SNo
OPEN emp_cursor_
FETCH NEXT FROM emp_cursor_ INTO @SNo,@SName,@SDob,@SDod,@SDType
WHILE @@FETCH_STATUS = 0
BEGIN
   IF ISNULL(LTRIM(RTRIM(@SName)),'') <> ''
   BEGIN
      SET @SName = LTRIM(RTRIM(@SName))
      IF EXISTS (SELECT 1 FROM tblSpouse WHERE EmpInfoId=@EmpId AND ISNULL(SNo,'')=ISNULL(@SNo,''))
         UPDATE tblSpouse SET SName=@SName, SDob=TRY_CONVERT(datetime,@SDob), SDod=TRY_CONVERT(datetime,@SDod), SDType=@SDType, IsActive=1, UpdateDate=GETDATE()
         WHERE EmpInfoId=@EmpId AND ISNULL(SNo,'')=ISNULL(@SNo,'')
      ELSE
         INSERT INTO tblSpouse (SNo,SName,SDob,SDod,SDType,EmpInfoId,IsActive,EntryDate)
         VALUES (@SNo,@SName,TRY_CONVERT(datetime,@SDob),TRY_CONVERT(datetime,@SDod),@SDType,@EmpId,1,GETDATE())

      -- first spouse mirrored to tblEmpGeneralInfo for existing screens/reports
      IF (@SNo='01')
         UPDATE tblEmpGeneralInfo SET SpouseName=@SName, SpouseDateOfBirth=TRY_CONVERT(date,@SDob) WHERE EmpInfoId=@EmpId

      IF (@SDType='Yes' AND NOT EXISTS (SELECT 1 FROM tblDepartedInfo WHERE EmpInfoId=@EmpId AND Relative='Spouse' AND Name=@SName))
         INSERT INTO tblDepartedInfo (EmpInfoId,Relative,Name,DeathofDate) VALUES (@EmpId,'Spouse',@SName,TRY_CONVERT(date,@SDod))
   END
   FETCH NEXT FROM emp_cursor_ INTO @SNo,@SName,@SDob,@SDod,@SDType
END
CLOSE emp_cursor_;
DEALLOCATE emp_cursor_;
IF @WarnMsg <> '' EXEC dbo.sp_SAP_Log @SapEmpId, 'Update', 'Warning', @WarnMsg
COMMIT TRAN
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN
    DECLARE @ErrMsg nvarchar(max) = ERROR_MESSAGE() + ' (line ' + CAST(ERROR_LINE() AS varchar(10)) + ')'
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Error' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Update', 'Error', @ErrMsg
END CATCH
--Children Insert End

 


END
END
ELSE
BEGIN
    -- employee not in HRIS yet (HR row not processed): hold, retried hourly by SAP_RetryHold
    DECLARE @HoldId int
    SELECT TOP 1 @HoldId = EmpId FROM tbl_Sap_EmployeeGeneralInfo WHERE Pernr=@Pernr AND Status='1' AND convert(date,ServerDateTime)=convert(date,@ServerDate) ORDER BY EmpId DESC
    IF @HoldId IS NOT NULL
    BEGIN
        UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Hold' WHERE EmpId=@HoldId
        EXEC dbo.sp_SAP_Log @HoldId, 'Update', 'Hold', 'Employee not in tblEmpGeneralInfo yet (HR action not processed)'
    END
END
END
GO
-- ---------------------------------------------------------------- sp_SAP_SeparationAction
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_SAP_SeparationAction', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_SAP_SeparationAction] AS RETURN 0;');
GO
ALTER PROCEDURE [dbo].[sp_SAP_SeparationAction]       
	   @Pernr  nvarchar(max)=NULL,
	   @ServerDate  date=NULL
	   --@Action   nvarchar(max)=NULL,
	   --@EntryBy  nvarchar(max)=NULL    		  
AS
BEGIN


IF EXISTS(SELECT  Pernr from  tbl_Sap_EmployeeGeneralInfo WHERE Pernr=@Pernr  AND Action  ='SR'  and Status!='Approved' and convert(date,ServerDateTime) = convert(date,@ServerDate))
BEGIN 
DECLARE @SapEmpId INT = NULL
DECLARE @EmpId INT = NULL
DECLARE @ComId INT = NULL
DECLARE @DIV INT = NULL
DECLARE @DIVWingId INT = NULL
DECLARE @SectionId  INT = NULL
DECLARE @DGs nvarchar(max) = NULL
DECLARE @Dept INT = NULL
DECLARE @Salaryocation INT =NULL
DECLARE @PlaceId nvarchar(max) =NULL
DECLARE @ReportingId INT =NULL
DECLARE @KPIApproveId INT =NULL
DECLARE @PreEmpId INT =NULL


DECLARE @SalaryGradeId INT= NULL
DECLARE @SalaryStepId INT= NULL
DECLARE @CAT INT= NULL
DECLARE @EmpTypeId INT= NULL
DECLARE @RsId INT= 0
DECLARE @ActionReason nvarchar(max) =NULL 
DECLARE @ActDate date


select top 1 @SapEmpId=EmpId from  tbl_Sap_EmployeeGeneralInfo  WHERE Pernr=@Pernr  AND Action  ='SR'  and convert(date,ServerDateTime) = convert(date,@ServerDate)  and Status!='Approved'   order by EmpId desc

SELECT @ComId=CompanyId from tblCompanyInfo Where SAP_ComCode IN (SELECT  CompCode from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
SELECT @EmpTypeId=EmpTypeId from tblEmployeeType Where EmpTypeSAP_Code IN (SELECT  EmpTypeId from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
SELECT @EmpId=EmpInfoId from tblEmpGeneralInfo   WHERE EmpMasterCode=@Pernr
IF @ComId IS NULL SELECT @ComId=CompanyId FROM tblEmpGeneralInfo WHERE EmpInfoId=@EmpId
IF @EmpId IS NULL
BEGIN
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Hold' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Separation', 'Hold', 'Employee not in tblEmpGeneralInfo'
    RETURN
END
SELECT @DIV=DivisionId from tblDivision Where SAP_Code IN (SELECT  DivId from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
SELECT @Dept=DepartmentId from tblDepartment Where SAP_Code IN (SELECT  DeptId from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
SELECT @SectionId = SectionId from tblSection Where Sec_SAPCode IN (SELECT  SectionId from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
SELECT @Salaryocation=SalaryLoationId from tblSalaryLocation Where JoinIdSalaryLocation IN (SELECT  Office from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)


SELECT @ActDate=    ActDate from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId 

 



 SELECT  @SalaryGradeId=SalaryGradeId from tblSalaryGrade Where GradeCode IN (SELECT  SalGrade from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
 SELECT  @CAT=EmpCategoryId from tblEmpCategory Where  EmpCategoryName IN (SELECT  EmpCat from  tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
 SELECT  @DGs=DesignationId FROM tblDesignation dg   
WHERE dg.Designation  IN (SELECT DesigId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE EmpId=@SapEmpId)   
 SELECT  @ReportingId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT ReportId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE EmpId=@SapEmpId)   
 SELECT  @KPIApproveId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT kpiApprId
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE EmpId=@SapEmpId)  
 SELECT  @PreEmpId=EmpInfoId FROM  tblEmpGeneralInfo e   
WHERE e.EmpMasterCode  IN (SELECT e.PreviousEmpCode
FROM tbl_Sap_EmployeeGeneralInfo E 
WHERE EmpId=@SapEmpId)  
SELECT @ActionReason= JobLeftType from tblJobLeftType Where  SAPMappingCode IN (SELECT  ActionReason from   tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
 SELECT @PlaceId=JobLocationID from tblJobLocation Where  Location IN (SELECT  Place from   tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)
 SELECT @RsId=JobLeftTypeId from tblJobLeftType Where  SAPMappingCode IN (SELECT  ActionReason from   tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId)

 if(@RsId=0)
 begin
 set @RsId=16
set  @ActionReason='Other'
 DECLARE @RsWarn nvarchar(max)
 SELECT @RsWarn = 'ActionReason ''' + ISNULL(ActionReason,'') + ''' not in tblJobLeftType.SAPMappingCode, used Other' FROM tbl_Sap_EmployeeGeneralInfo WHERE EmpId=@SapEmpId
 EXEC dbo.sp_SAP_Log @SapEmpId, 'Separation', 'Warning', @RsWarn
 end
BEGIN TRY
BEGIN TRAN


 Declare @jobleftCount int =0
 select @jobleftCount= count(EmployeeId) from tblEmployeeJobLeft where EmployeeId=@EmpId

 if  @jobleftCount = 0

 begin
 
INSERT INTO [dbo].[tblEmployeeJobLeft]
           (CompanyId
           ,EmployeeId
           ,JobLeftTypeId
           ,JobLeftDate
           ,Reason,
          
            IsClearanceForm,
IsExitInterview,
SubmissionDate,
AutoProcess

         )
     VALUES
           (@ComId
           ,@EmpId
           ,@RsId
           ,@ActDate
           ,@ActionReason ,
1,
0,
getdate(),'Manually Updated') 


UPDATE dbo.tblEmpGeneralInfo SET IsActive = 0,InactiveReason = @ActionReason , EmployeeStatus = 'InActive' ,   UpdateDate=GETDATE() WHERE EmpInfoId = @EmpId

 UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Approved' WHERE  EmpId=@SapEmpId

 end
 else
 begin
 -- already separated in HRIS (manual entry): nothing to write, mark the SAP row done so it stops pending
 UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Approved' WHERE  EmpId=@SapEmpId
 EXEC dbo.sp_SAP_Log @SapEmpId, 'Separation', 'Skipped', 'tblEmployeeJobLeft row already exists; employee already inactive in HRIS'
 end
COMMIT TRAN
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN
    DECLARE @ErrMsg nvarchar(max) = ERROR_MESSAGE() + ' (line ' + CAST(ERROR_LINE() AS varchar(10)) + ')'
    UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Error' WHERE EmpId=@SapEmpId
    EXEC dbo.sp_SAP_Log @SapEmpId, 'Separation', 'Error', @ErrMsg
END CATCH

END

END
GO
-- ---------------------------------------------------------------- SAP_Update
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.SAP_Update', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[SAP_Update] AS RETURN 0;');
GO
-- =============================================
-- Author:		<Author,,Name>
-- Create date: <Create Date,,>
-- Description:	<Description,,>
-- =============================================
ALTER PROCEDURE [dbo].[SAP_Update] -- sp_GetQuaterByYear '01-Jul-2018','30-Jun-2019'
	-- Add the parameters for the stored procedure here
	
AS
BEGIN
	
DECLARE @SupplierId nvarchar(max)
DECLARE @SupplierName nvarchar(max)

--------------------------------------------------------
DECLARE @MyCursor CURSOR
SET @MyCursor = CURSOR FAST_FORWARD
FOR
---------------
--select Pernr,ServerDateTime from tbl_Sap_EmployeeGeneralInfo where   Action='HR'  and Status='1' order by Pernr,ServerDateTime asc
select Pernr,ServerDateTime from tbl_Sap_EmployeeGeneralInfo where  Status='1'  and Action<>'HR' order by Pernr,ServerDateTime asc
--select Pernr,ServerDateTime from tbl_Sap_EmployeeGeneralInfo where Action='SR' and Status='1' 
----------
OPEN @MyCursor
FETCH NEXT FROM @MyCursor
INTO 
@SupplierId,@SupplierName

WHILE @@FETCH_STATUS = 0
BEGIN
--exec sp_Save_Insert_EmployeeInformationSap_To_System @SupplierId,@SupplierName
exec sp_Update_EmployeeInformationSap_To_System @SupplierId,@SupplierName
--exec sp_SAP_SeparationAction @SupplierId,@SupplierName
FETCH NEXT FROM @MyCursor
INTO 

@SupplierId,@SupplierName

END
CLOSE @MyCursor
DEALLOCATE @MyCursor

-- rows no job step handles (e.g. DS, DP): hold + log so they are visible; SAP_RetryHold re-queues them hourly
INSERT INTO dbo.tbl_SAP_SyncLog (SapEmpId, Pernr, Action, Step, Outcome, Message)
SELECT EmpId, LEFT(Pernr,50), LEFT(Action,20), 'SAP_Update', 'Hold', 'No job step handles action code ''' + ISNULL(Action,'') + ''''
FROM tbl_Sap_EmployeeGeneralInfo WHERE Status='1' AND ISNULL(Action,'') NOT IN ('HR','SR')
UPDATE tbl_Sap_EmployeeGeneralInfo SET Status='Hold' WHERE Status='1' AND ISNULL(Action,'') NOT IN ('HR','SR')




--select * from tblSupevisorMenuApproval

--sp_SAP_DiciplinaryAction
--select * from tblEmpGeneralInfo where EmpMasterCode='20137'
--select * from tblDivision
--select * from tblDepartment
--select * from tblSection
--select * from tblSalaryLocation 
--select * from tblJobLocation
--select * from tblDesignation 
--select * from tblSalaryGrade
--select * from tblSalaryStep










END
GO
-- ---------------------------------------------------------------- sp_GET_FamilyMemberByEmp
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_GET_FamilyMemberByEmp', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_FamilyMemberByEmp] AS RETURN 0;');
GO
ALTER PROCEDURE [dbo].[sp_GET_FamilyMemberByEmp] -- sp_AutoGenerateNumer 'tblTrainingBudgetMaster','TrainingBudgetNumber','2/1/2019' exec sp_GET_FamilyMemberByEmp 930
	-- Add the parameters for the stored procedure here
	@Id INT
AS
BEGIN
	
--Select isnull( 'Father - '+FatherName,'')  as Family from tblEmpGeneralInfo Where      EmpInfoId= @Id

--Union All

--Select  isnull( 'Mother - '+ MotherName,'') as Family from tblEmpGeneralInfo Where   EmpInfoId= @Id

--Union All 

--Select     isnull( 'Spouse - '+ SpouseName,'') as Family from tblEmpGeneralInfo Where   EmpInfoId= @Id

--Union All 

--Select   isnull( 'Children - '+ ChildrenName,'') as Family from tblEmpChildren where IsActive =1 and EmpInfoId = @Id


Select isnull( 'SELF - '+EmpName,'')  as Family , E.EmpInfoId , DATEDIFF(YEAR,DateOfBirth,GETDATE()) AGE from tblEmpGeneralInfo E Where  E.EmpInfoId = @Id

Union All

Select isnull( 'Father - '+FatherName,'')  as Family , E.EmpInfoId, DATEDIFF(YEAR,FatherDOB,GETDATE()) AGE from tblEmpGeneralInfo    E
Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Father' AND EmpInfoId=@Id)and E.EmpInfoId= @Id 

Union All

Select  isnull( 'Mother - '+ MotherName,'') as Family, E.EmpInfoId , DATEDIFF(YEAR,MotherDOB,GETDATE()) AGE from tblEmpGeneralInfo E

Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Mother' AND EmpInfoId=@Id)and E.EmpInfoId= @Id 
Union All 

Select  isnull( 'Spouse - '+ S.SName,'') as Family, S.EmpInfoId, DATEDIFF(YEAR,S.SDob,GETDATE()) AGE from tblSpouse S
Where  S.IsActive=1 and S.EmpInfoId= @Id and NOT EXISTS (Select 1 from tblDepartedInfo D WHere D.Relative='Spouse' AND D.EmpInfoId=S.EmpInfoId AND D.Name=S.SName)

Union All 

SELECT TOP 2 
    ISNULL('Children - ' + ChildrenName, '') AS Family, 
    E.EmpInfoId, 
    DATEDIFF(YEAR, ChildrenDOB, GETDATE()) AS AGE 
FROM 
    tblEmpChildren E
WHERE 
    E.EmpInfoId = @Id
   
    AND IsActive = 1 
    AND isnull(ChildrenMaritalStatus,'') != 'Married' 
    AND DATEDIFF(YEAR, ChildrenDOB, GETDATE()) <= 25
ORDER BY 
    AGE ASC;

	
END
GO
-- ---------------------------------------------------------------- sp_GET_FamilyMemberByEmp_dEATH
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_GET_FamilyMemberByEmp_dEATH', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_FamilyMemberByEmp_dEATH] AS RETURN 0;');
GO
ALTER PROCEDURE [dbo].[sp_GET_FamilyMemberByEmp_dEATH] -- sp_AutoGenerateNumer 'tblTrainingBudgetMaster','TrainingBudgetNumber','2/1/2019' exec sp_GET_FamilyMemberByEmp 930
	-- Add the parameters for the stored procedure here
	@Id INT
AS
BEGIN
	
Select isnull( 'Father - '+FatherName,'')  as Family from tblEmpGeneralInfo Where      EmpInfoId= @Id

Union All

Select  isnull( 'Mother - '+ MotherName,'') as Family from tblEmpGeneralInfo Where   EmpInfoId= @Id

Union All 

Select     isnull( 'Spouse - '+ SName,'') as Family from tblSpouse Where IsActive=1 and  EmpInfoId= @Id

Union All 

Select   isnull( 'Children - '+ ChildrenName,'') as Family from tblEmpChildren where IsActive =1 and EmpInfoId = @Id


--Select isnull( 'Father - '+FatherName,'')  as Family , E.EmpInfoId from tblEmpGeneralInfo    E
--Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Father' AND EmpInfoId=@Id)and E.EmpInfoId= @Id 

--Union All

--Select  isnull( 'Mother - '+ MotherName,'') as Family, E.EmpInfoId from tblEmpGeneralInfo E

--Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Mother' AND EmpInfoId=@Id)and E.EmpInfoId= @Id 
--Union All 

--Select  isnull( 'Spouse - '+ SpouseName,'') as Family, E.EmpInfoId from tblEmpGeneralInfo E

--Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Spouse' AND EmpInfoId=@Id)and E.EmpInfoId= @Id 

--Union All 

--Select   isnull( 'Children - '+ ChildrenName,'') as Family, E.EmpInfoId from tblEmpChildren E

--Where  E.EmpInfoId NOT in (Select EmpInfoId from tblDepartedInfo WHere  Relative='Children' AND EmpInfoId=@Id) and IsActive =1 and ChildrenMaritalStatus !='Married' AND DATEDIFF(YEAR,ChildrenDOB,GETDATE()) <= 25  and E.EmpInfoId= @Id 
	
END
GO
-- ---------------------------------------------------------------- sp_GET_SupervisedEmployeesByDivision
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_GET_SupervisedEmployeesByDivision', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_SupervisedEmployeesByDivision] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_GET_SupervisedEmployeesByDivision
    @SupervisorEmpId BIGINT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @DivId INT, @CompId INT;
    SELECT @DivId = DivisionId, @CompId = CompanyId FROM dbo.tblEmpGeneralInfo WHERE EmpInfoId = @SupervisorEmpId;

    SELECT 
        e.EmpInfoId, 
        e.EmpMasterCode, 
        e.EmpName, 
        ISNULL(des.Designation, '') AS Designation, 
        ISNULL(div.DivisionName, '') AS DivisionName
    FROM dbo.tblEmpGeneralInfo e
    LEFT JOIN dbo.tblDesignation des ON e.DesignationId = des.DesignationId
    LEFT JOIN dbo.tblDivision div ON e.DivisionId = div.DivisionId
    WHERE e.EmpInfoId <> @SupervisorEmpId
      AND e.IsActive = 1
      AND (@DivId IS NULL OR e.DivisionId = @DivId)
      AND (@CompId IS NULL OR e.CompanyId = @CompId)
    ORDER BY 
        CASE WHEN ISNUMERIC(e.EmpMasterCode) = 1 THEN CAST(e.EmpMasterCode AS BIGINT) ELSE 999999999 END ASC, 
        e.EmpMasterCode ASC;
END
GO
-- ---------------------------------------------------------------- sp_GET_ClearanceForwardingDetailById
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_GET_ClearanceForwardingDetailById', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_ClearanceForwardingDetailById] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_GET_ClearanceForwardingDetailById
    @ClearanceForwardingId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        d.ClearanceForwardingDetailId,
        d.ClearanceForwardingId,
        d.SupervisedEmployeeId,
        se.EmpMasterCode,
        se.EmpName,
        des.Designation,
        d.Status,
        d.OrderNo,
        ISNULL(div.DivisionName, '') AS DivisionName
    FROM dbo.tblClearanceForwardingDetail d
    INNER JOIN dbo.tblEmpGeneralInfo se ON se.EmpInfoId = d.SupervisedEmployeeId
    LEFT JOIN dbo.tblDesignation des ON des.DesignationId = se.DesignationId
    LEFT JOIN dbo.tblDivision div ON se.DivisionId = div.DivisionId
    WHERE d.ClearanceForwardingId = @ClearanceForwardingId
    ORDER BY ISNULL(d.OrderNo, 9999) ASC, d.ClearanceForwardingDetailId ASC;
END
GO
-- ---------------------------------------------------------------- sp_GET_ClearanceForwardingList
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_GET_ClearanceForwardingList', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_ClearanceForwardingList] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_GET_ClearanceForwardingList
    @CompanyId INT = NULL,
    @EmployeeId BIGINT = NULL,
    @DateFrom DATETIME = NULL,
    @DateTo DATETIME = NULL,
    @Status VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        m.ClearanceForwardingId,
        m.CompanyId,
        c.CompanyName,
        m.EmployeeId,
        emp.EmpMasterCode,
        emp.EmpName,
        m.ForwardedBy,
        fb.UserName AS ForwardedByName,
        m.ForwardedDate,
        m.Status,
        m.Remarks,
        STUFF((
            SELECT ', ' + se.EmpName + CASE WHEN ISNULL(d.OrderNo, 1) = 1 THEN ' (Primary Person)' ELSE '' END
            FROM dbo.tblClearanceForwardingDetail d
            INNER JOIN dbo.tblEmpGeneralInfo se ON se.EmpInfoId = d.SupervisedEmployeeId
            WHERE d.ClearanceForwardingId = m.ClearanceForwardingId
            ORDER BY ISNULL(d.OrderNo, 99999), d.ClearanceForwardingDetailId ASC
            FOR XML PATH('')
        ), 1, 2, '') AS SupervisedEmployeeNames
    FROM dbo.tblClearanceForwardingMaster m
    INNER JOIN dbo.tblCompanyInfo c ON c.CompanyId = m.CompanyId
    INNER JOIN dbo.tblEmpGeneralInfo emp ON emp.EmpInfoId = m.EmployeeId
    LEFT JOIN dbo.tblUser fb ON fb.UserId = m.ForwardedBy
    WHERE (@CompanyId IS NULL OR m.CompanyId = @CompanyId)
      AND (@EmployeeId IS NULL OR m.EmployeeId = @EmployeeId)
      AND (@DateFrom IS NULL OR m.ForwardedDate >= @DateFrom)
      AND (@DateTo IS NULL OR m.ForwardedDate < DATEADD(DAY, 1, @DateTo))
      AND (@Status IS NULL OR @Status = '' OR m.Status = @Status)
    ORDER BY m.ForwardedDate DESC;
END
GO
-- ---------------------------------------------------------------- sp_Delete_ClearanceForwardingDetailsPending
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Delete_ClearanceForwardingDetailsPending', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Delete_ClearanceForwardingDetailsPending] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_Delete_ClearanceForwardingDetailsPending
    @ClearanceForwardingId INT
AS
BEGIN
    SET NOCOUNT ON;

    DELETE FROM dbo.tblClearanceForwardingDetail
    WHERE ClearanceForwardingId = @ClearanceForwardingId
      AND Status = 'Pending';
END
GO
-- ---------------------------------------------------------------- sp_Update_ClearanceForwardingMaster
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Update_ClearanceForwardingMaster', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Update_ClearanceForwardingMaster] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_Update_ClearanceForwardingMaster
    @ClearanceForwardingId INT,
    @Remarks NVARCHAR(500) = NULL,
    @UpdateBy NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE dbo.tblClearanceForwardingMaster
       SET Remarks = @Remarks,
           UpdateBy = @UpdateBy,
           UpdateDate = GETDATE()
     WHERE ClearanceForwardingId = @ClearanceForwardingId;
END
GO
-- ---------------------------------------------------------------- sp_Save_ClearanceForwardingDetail
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Save_ClearanceForwardingDetail', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Save_ClearanceForwardingDetail] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_Save_ClearanceForwardingDetail
    @ClearanceForwardingId INT,
    @SupervisedEmployeeId BIGINT,
    @OrderNo INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.tblClearanceForwardingDetail
        (ClearanceForwardingId, SupervisedEmployeeId, Status, OrderNo)
    VALUES
        (@ClearanceForwardingId, @SupervisedEmployeeId, 'Pending', @OrderNo);
END
GO
-- ---------------------------------------------------------------- sp_Update_ClearanceForwardingComplete
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.sp_Update_ClearanceForwardingComplete', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Update_ClearanceForwardingComplete] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_Update_ClearanceForwardingComplete
    @ClearanceForwardingDetailId INT,
    @CompletedBy BIGINT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @MasterId INT;
    DECLARE @Updated INT;

    BEGIN TRAN;

    UPDATE dbo.tblClearanceForwardingDetail
       SET Status = 'Done',
           CompletedBy = @CompletedBy,
           CompletedDate = GETDATE()
     WHERE ClearanceForwardingDetailId = @ClearanceForwardingDetailId
       AND SupervisedEmployeeId = @CompletedBy
       AND Status = 'Pending';

    SET @Updated = @@ROWCOUNT;

    IF @Updated > 0
    BEGIN
        SELECT @MasterId = ClearanceForwardingId
        FROM dbo.tblClearanceForwardingDetail
        WHERE ClearanceForwardingDetailId = @ClearanceForwardingDetailId;

        UPDATE dbo.tblClearanceForwardingMaster
           SET Status = 'Done'
         WHERE ClearanceForwardingId = @MasterId
           AND Status <> 'Done';
    END

    COMMIT TRAN;

    SELECT @Updated;
END
GO
-- ---------------------------------------------------------------- sp_Save_ClearanceForwardingMaster
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_Save_ClearanceForwardingMaster', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_Save_ClearanceForwardingMaster] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_Save_ClearanceForwardingMaster
    @CompanyId INT,
    @EmployeeId BIGINT,
    @ForwardedBy INT,
    @Remarks NVARCHAR(500) = NULL,
    @EntryBy NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.tblClearanceForwardingMaster
        (CompanyId, EmployeeId, ForwardedBy, ForwardedDate, Status, Remarks, EntryBy, EntryDate)
    VALUES
        (@CompanyId, @EmployeeId, @ForwardedBy, GETDATE(), 'Forwarded', @Remarks, @EntryBy, GETDATE());

    SELECT SCOPE_IDENTITY();
END
GO
-- ---------------------------------------------------------------- sp_GET_ClearanceForwardingCheckDuplicate
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_GET_ClearanceForwardingCheckDuplicate', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_ClearanceForwardingCheckDuplicate] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_GET_ClearanceForwardingCheckDuplicate
    @CompanyId INT,
    @EmployeeId BIGINT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT TOP 1 ClearanceForwardingId
    FROM dbo.tblClearanceForwardingMaster
    WHERE CompanyId = @CompanyId
      AND EmployeeId = @EmployeeId
      AND Status = 'Forwarded';
END
GO
-- ---------------------------------------------------------------- sp_GET_ClearanceForwardingMasterById
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER OFF;
GO
IF OBJECT_ID(N'dbo.sp_GET_ClearanceForwardingMasterById', N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.[sp_GET_ClearanceForwardingMasterById] AS RETURN 0;');
GO
ALTER PROCEDURE dbo.sp_GET_ClearanceForwardingMasterById
    @ClearanceForwardingId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        m.ClearanceForwardingId,
        m.CompanyId,
        c.CompanyName,
        m.EmployeeId,
        emp.EmpMasterCode,
        emp.EmpName,
        m.ForwardedBy,
        fb.UserName AS ForwardedByName,
        m.ForwardedDate,
        m.Status,
        m.Remarks
    FROM dbo.tblClearanceForwardingMaster m
    INNER JOIN dbo.tblCompanyInfo c ON c.CompanyId = m.CompanyId
    INNER JOIN dbo.tblEmpGeneralInfo emp ON emp.EmpInfoId = m.EmployeeId
    LEFT JOIN dbo.tblUser fb ON fb.UserId = m.ForwardedBy
    WHERE m.ClearanceForwardingId = @ClearanceForwardingId;
END
GO
/* =====================================================================
   PART 3 - WEB USER sap06 + MENU PERMISSION        (database: HRIS_SMC_DB)
   Creates web login "sap06" with access to one page only:
   Employee Details (../UserSetup/EmployeeInfoList.aspx), Add/View/Edit/Delete.
   Safe to re-run: every insert checks first; an existing user keeps its
   password and other settings.
   >>> SET @Password BELOW BEFORE RUNNING. It is left empty on purpose so the
       password is not stored in the script file; while it is empty and the
       user does not exist yet, this part is skipped.
   ===================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @Login    nvarchar(200) = N'sap06';
DECLARE @Password nvarchar(200) = N'';          -- <<< type the password here
DECLARE @Url      nvarchar(400) = N'../UserSetup/EmployeeInfoList.aspx';
DECLARE @Group    nvarchar(200) = N'EmployeeInfoList Only';

DECLARE @uid int, @gid int, @pid int, @menu int;
SELECT @uid = UserId FROM dbo.tblUser WHERE UserName = @Login;
SELECT @menu = MIN(MainMenuId) FROM dbo.tblMainMenu WHERE URL = @Url;

IF @menu IS NULL
    PRINT 'PART 3 skipped: menu ' + @Url + ' not found in tblMainMenu';
ELSE IF @uid IS NULL AND @Password = N''
    PRINT 'PART 3 skipped: set @Password to create user ' + @Login;
ELSE
BEGIN
    BEGIN TRAN;

    IF @uid IS NULL
    BEGIN
        INSERT INTO dbo.tblUser (UserName, [Password], UserTypeId, IsActive, Remarks, EntryDate, IsmainDasboard, isPassChanged)
        VALUES (@Login, @Password, 1, 1, N'Test user: menu access to UserSetup/EmployeeInfoList.aspx only', GETDATE(), 0, 1);
        SET @uid = SCOPE_IDENTITY();
        PRINT 'user created: ' + @Login;
    END
    ELSE PRINT 'user already exists - not changed: ' + @Login;

    -- companies the user may work in (1 and 2, where they exist)
    INSERT INTO dbo.tblUserCompanyMaping (UserId, CompanyId, IsActive)
    SELECT @uid, c.CompanyId, 1 FROM dbo.tblCompanyInfo c
    WHERE c.CompanyId IN (1, 2)
      AND NOT EXISTS (SELECT 1 FROM dbo.tblUserCompanyMaping m WHERE m.UserId = @uid AND m.CompanyId = c.CompanyId);

    -- menu group holding only that page
    SELECT @gid = MIN(MenuGroupSetupId) FROM dbo.tblMenuGroupSetup WHERE MenuGroupName = @Group;
    IF @gid IS NULL
    BEGIN
        INSERT INTO dbo.tblMenuGroupSetup (CompanyId, MenuGroupName, MenuGroupDescription, MenuTypeId, EntryDate, IsActive)
        VALUES (-1, @Group, N'Only ' + @Url, 0, GETDATE(), 1);
        SET @gid = SCOPE_IDENTITY();
    END
    IF NOT EXISTS (SELECT 1 FROM dbo.tblMenuGroupSetupDetail WHERE MenuGroupSetupId = @gid AND MainMenuId = @menu)
        INSERT INTO dbo.tblMenuGroupSetupDetail (MenuGroupSetupId, MainMenuId, IsActive, [Add], [View], [Edit], [Delete])
        VALUES (@gid, @menu, 1, 1, 1, 1, 1);

    -- give the group to the user
    SELECT @pid = MIN(MenuGroupPermissionId) FROM dbo.tblMenuGroupPermission WHERE UserId = @uid;
    IF @pid IS NULL
    BEGIN
        INSERT INTO dbo.tblMenuGroupPermission (CompanyId, UserId, EntryDate, IsActive) VALUES (-1, @uid, GETDATE(), 1);
        SET @pid = SCOPE_IDENTITY();
    END
    IF NOT EXISTS (SELECT 1 FROM dbo.tblMenuGroupPermissionDtl WHERE MenuGroupPermissionId = @pid AND MenuGroupSetupId = @gid)
        INSERT INTO dbo.tblMenuGroupPermissionDtl (MenuGroupPermissionId, MenuGroupSetupId, IsActive) VALUES (@pid, @gid, 1);

    COMMIT;

    -- check: the pages this user can open
    SELECT u.UserId, u.UserName, g.MenuGroupName, m.MenuName, m.URL, sd.[Add], sd.[View], sd.[Edit], sd.[Delete]
    FROM dbo.tblUser u
    JOIN dbo.tblMenuGroupPermission p ON p.UserId = u.UserId AND p.IsActive = 1
    JOIN dbo.tblMenuGroupPermissionDtl d ON d.MenuGroupPermissionId = p.MenuGroupPermissionId AND d.IsActive = 1
    JOIN dbo.tblMenuGroupSetup g ON g.MenuGroupSetupId = d.MenuGroupSetupId
    JOIN dbo.tblMenuGroupSetupDetail sd ON sd.MenuGroupSetupId = g.MenuGroupSetupId AND sd.IsActive = 1
    JOIN dbo.tblMainMenu m ON m.MainMenuId = sd.MainMenuId
    WHERE u.UserId = @uid;
END
GO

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

SET NOEXEC OFF;
GO

