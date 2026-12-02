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
