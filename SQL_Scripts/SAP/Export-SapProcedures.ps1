# Builds ONE deploy file, HRIS_SAP_Clearance_Deploy.sql =
#   01 (tables + spouse data) + a check that everything the procedures need exists
#   + the procedures/view below, as they are NOW in the database + 03 (web user + menu) + 04 (Agent job)
# Read-only: it only runs SELECTs on the catalog views and changes nothing in the database.
# Default source is MainSite\Web.config (live); no password is stored in this file.
# Usage:  powershell -File SQL_Scripts\SAP\Export-SapProcedures.ps1 [-ConnectionString "Server=...;Database=HRIS_SMC_DB;Integrated Security=true"]
param(
    [string]$ConnectionString,
    [string]$OutFile = "$PSScriptRoot\HRIS_SAP_Clearance_Deploy.sql"
)
$ErrorActionPreference = 'Stop'

# Export order = run order (log proc first, the rest call it).
$names = 'sp_SAP_Log', 'vw_SAP_SyncStatus', 'SAP_RetryHold',
         'sp_Save_Insert_EmployeeInformationSap_To_System', 'sp_Update_EmployeeInformationSap_To_System',
         'sp_SAP_SeparationAction', 'SAP_Update',
         'sp_GET_FamilyMemberByEmp', 'sp_GET_FamilyMemberByEmp_dEATH',
         'sp_GET_SupervisedEmployeesByDivision', 'sp_GET_ClearanceForwardingDetailById', 'sp_GET_ClearanceForwardingList',
         'sp_Delete_ClearanceForwardingDetailsPending', 'sp_Update_ClearanceForwardingMaster',
         'sp_Save_ClearanceForwardingDetail', 'sp_Update_ClearanceForwardingComplete',
         'sp_Save_ClearanceForwardingMaster', 'sp_GET_ClearanceForwardingCheckDuplicate', 'sp_GET_ClearanceForwardingMasterById'
# keyword used in ALTER and the body of the empty object created when it is missing
$kinds = @{ 'SQL_STORED_PROCEDURE' = @('PROCEDURE', 'PROC(?:EDURE)?', 'AS RETURN 0;', 'P'); 'VIEW' = @('VIEW', 'VIEW', 'AS SELECT 1 AS x;', 'V') }

if (-not $ConnectionString) {
    [xml]$cfg = Get-Content (Join-Path $PSScriptRoot '..\..\MainSite\Web.config')
    $ConnectionString = ($cfg.configuration.connectionStrings.add | Where-Object { $_.name -eq 'SolutionConnectionStringHRIS_SMC' } | Select-Object -First 1).connectionString
}

function Get-Table($conn, [string]$sql, [hashtable]$params = @{}) {
    $cmd = $conn.CreateCommand(); $cmd.CommandText = $sql
    foreach ($k in $params.Keys) { [void]$cmd.Parameters.AddWithValue($k, $params[$k]) }
    $t = New-Object System.Data.DataTable
    [void](New-Object System.Data.SqlClient.SqlDataAdapter $cmd).Fill($t)
    , $t
}

$conn = New-Object System.Data.SqlClient.SqlConnection $ConnectionString
$conn.Open()
try {
    $dt = Get-Table $conn @"
SELECT o.name, o.type_desc, o.modify_date, m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier,
       @@SERVERNAME AS srv, DB_NAME() AS db
FROM sys.objects o JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.is_ms_shipped = 0 AND o.schema_id = SCHEMA_ID('dbo')
"@
    if ($dt.Rows.Count -eq 0) { throw 'No procedures found - wrong database?' }
    $src = "$($dt.Rows[0].srv) / $($dt.Rows[0].db)"
    $byName = @{}; foreach ($r in $dt.Rows) { $byName[$r.name] = $r }
    $missing = $names | Where-Object { -not $byName[$_] -or -not $kinds[$byName[$_].type_desc] }
    if ($missing) { throw "Not found as a procedure/view in ${src}: $($missing -join ', '). Nothing written." }

    # every table / column / procedure the exported objects read or write (objects of this script itself left out)
    $need = @{}
    foreach ($n in $names) {
        $deps = Get-Table $conn "SELECT referenced_entity_name AS ent, referenced_minor_name AS col FROM sys.dm_sql_referenced_entities(N'dbo.' + QUOTENAME(@n), 'OBJECT') WHERE referenced_id IS NOT NULL" @{ '@n' = $n }
        foreach ($d in $deps.Rows) {
            if ($names -contains $d.ent) { continue }
            $need["$($d.ent)|"] = $true
            if ($d.col -isnot [DBNull]) { $need["$($d.ent)|$($d.col)"] = $true }
        }
    }
} finally { $conn.Close() }
if ($need.Count -eq 0) { throw 'Self-check failed: no dependencies found for the exported objects.' }

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine(@"
/* =====================================================================
   HRIS : SAP sync + spouse + clearance forwarding + sap06 web user + Agent job - full deploy script
   Built by Export-SapProcedures.ps1 on $(Get-Date -Format 'yyyy-MM-dd HH:mm'); procedures read from $src.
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
"@)
[void]$sb.AppendLine((Get-Content "$PSScriptRoot\01_SAP_Schema.sql" -Raw))

$values = ($need.Keys | Sort-Object | ForEach-Object {
    $t, $c = $_ -split '\|', 2
    " (N'$($t.Replace("'", "''"))', " + $(if ($c) { "N'$($c.Replace("'", "''"))'" } else { 'NULL' }) + ")"
}) -join ",`r`n"
[void]$sb.AppendLine(@"
/* =====================================================================
   CHECK BEFORE PART 2 - every table and column the procedures below read or write
   must exist in this database ($($need.Count) items, taken from $src).
   If one is missing, nothing from here on is run: no procedure is changed.
   ===================================================================== */
DECLARE @miss nvarchar(max);
SET @miss = N'';
SELECT @miss = @miss + N'   ' + v.t + ISNULL(N'.' + v.c, N'') + NCHAR(13) + NCHAR(10)
FROM (VALUES
$values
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
"@)

$problems = @()
foreach ($n in $names) {
    $r = $byName[$n]
    $word, $rxWord, $stubBody, $typeCode = $kinds[$r.type_desc]
    # the real header: CREATE [OR ALTER] PROC|VIEW ... <this object's name>, exactly once
    $rx = [regex]("(?im)^(\s*)CREATE(?:\s+OR\s+ALTER)?\s+($rxWord\s+(?:\[?dbo\]?\s*\.\s*)?\[?" + [regex]::Escape($n) + "\]?)(?![\w\]])")
    if ($rx.Matches($r.definition).Count -ne 1) { $problems += $n; continue }
    $def = $rx.Replace($r.definition, '$1ALTER $2', 1).Trim()
    [void]$sb.AppendLine("GO")
    [void]$sb.AppendLine("-- ---------------------------------------------------------------- $n")
    [void]$sb.AppendLine("SET ANSI_NULLS " + $(if ($r.uses_ansi_nulls) { 'ON' } else { 'OFF' }) + ";")
    [void]$sb.AppendLine("SET QUOTED_IDENTIFIER " + $(if ($r.uses_quoted_identifier) { 'ON' } else { 'OFF' }) + ";")
    [void]$sb.AppendLine("GO")
    [void]$sb.AppendLine("IF OBJECT_ID(N'dbo.$n', N'$typeCode') IS NULL EXEC(N'CREATE $word dbo.[$n] $stubBody');")
    [void]$sb.AppendLine("GO")
    [void]$sb.AppendLine($def)
}
[void]$sb.AppendLine("GO")
[void]$sb.AppendLine((Get-Content "$PSScriptRoot\03_SAP_WebUser_MenuPermission.sql" -Raw))
[void]$sb.AppendLine((Get-Content "$PSScriptRoot\04_SAP_Job.sql" -Raw))
[void]$sb.AppendLine("SET NOEXEC OFF;")
[void]$sb.AppendLine("GO")

if ($problems) { throw "Header not found exactly once in: $($problems -join ', '). Nothing written - script these by hand." }
$text = $sb.ToString() -replace "`r?`n", "`r`n"   # one line-ending style, so SSMS does not ask to normalise
if (([regex]::Matches($text, '(?im)^\s*ALTER\s+(PROC(EDURE)?|VIEW)\s')).Count -ne $names.Count) { throw 'Self-check failed: ALTER count differs from the object list.' }
if ($text -match '(?im)^\s*CREATE\s+OR\s+ALTER\s') { throw 'Self-check failed: CREATE OR ALTER is still in the output (not supported before SQL Server 2016 SP1).' }
Set-Content -Path $OutFile -Value $text -Encoding UTF8

"Source   : $src"
"Written  : $OutFile"
"Exported : $($names.Count) procedures/views; dependency check covers $($need.Count) tables/columns"
$other = $dt.Rows | Where-Object { $names -notcontains $_.name -and $_.modify_date -ge [datetime]'2026-09-25' } | Sort-Object modify_date
if ($other) { "Other procedures/views changed since 2026-09-25 - NOT in this script:"; $other | ForEach-Object { "   $($_.modify_date.ToString('yyyy-MM-dd HH:mm'))  $($_.type_desc)  $($_.name)" } }
