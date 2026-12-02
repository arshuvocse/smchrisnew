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
