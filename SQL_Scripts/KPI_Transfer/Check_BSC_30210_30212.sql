/* READ-ONLY check: where is the BSC/OKR data of Moshiur (30210/53575) and Anamul (30212/53576)?
   Nothing is changed. Run on live and send the result. */
SET NOCOUNT ON;

DECLARE @E TABLE (Code varchar(20), EmpInfoId int, Kind varchar(3));
INSERT INTO @E SELECT EmpMasterCode, EmpInfoId, CASE WHEN EmpMasterCode IN ('30210','30212') THEN 'OLD' ELSE 'NEW' END
FROM tblEmpGeneralInfo WHERE EmpMasterCode IN ('30210','53575','30212','53576');

-- 1. employee rows
SELECT '1 Employee' Chk, e.Code, e.Kind, g.EmpInfoId, g.EmpName, g.CompanyId, g.DepartmentId, g.IsActive
FROM @E e JOIN tblEmpGeneralInfo g ON g.EmpInfoId = e.EmpInfoId ORDER BY g.EmpName, e.Kind;

-- 2. BSC KPI (self) master, all years
SELECT '2 BSC KPI' Chk, e.Code, e.Kind, s.BSCAppraisalSelfMasterId, s.FinancialYearId, s.ActionStatus, s.IsDelete
FROM @E e JOIN tblBSCAppraisalSelfMaster s ON s.EmpInfoId = e.EmpInfoId ORDER BY e.Code, s.FinancialYearId;

-- 3. BSC deadline rows (the list page needs this row on the SAME EmpInfoId and FY as the KPI)
SELECT '3 BSC Deadline' Chk, e.Code, e.Kind, d.KPIDeadLineMasterId, m.FinancialYearId, m.CompanyId, d.OptionInfo
FROM @E e JOIN tblBSCKPIDeadLineDetails d ON d.EmpinfoId = e.EmpInfoId
JOIN tblBSCKpiDeadlineMaster m ON m.KPIDeadLineMasterId = d.KPIDeadLineMasterId ORDER BY e.Code, m.FinancialYearId;

-- 4. OKR/BSC permission
SELECT '4 Permission' Chk, e.Code, e.Kind, p.FinancialYearId, p.KPIDeadLineMasterId, p.OperationType
FROM @E e JOIN tblBSCOKRPermission p ON p.EmpInfoId = e.EmpInfoId ORDER BY e.Code, p.FinancialYearId;

-- 5. BSC appraisal master
SELECT '5 BSC Appraisal' Chk, e.Code, e.Kind, a.BSCAppraisalMasterId, a.FinancialYearId, a.CurrentStatus
FROM @E e JOIN tblBSCAppraisalMaster a ON a.EmpInfoId = e.EmpInfoId ORDER BY e.Code, a.FinancialYearId;

-- 6. by mistake in the plain KPI tables?
SELECT '6 Plain KPI' Chk, e.Code, e.Kind, s.AppraisalSelfMasterId, s.FinancialYearId
FROM @E e JOIN tblAppraisalSelfMaster s ON s.EmpInfoId = e.EmpInfoId ORDER BY e.Code, s.FinancialYearId;
