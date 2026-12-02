-- 2026-11-21: returned bills (master ActionStatus='Review') no longer reduce Remaining Balance,
-- even when the latest log row is 'Verified' (MD Return writes Review then Verified).
-- Rollback: sp_GET_RemainingBalance_BACKUP_20261121.sql (change CREATE to ALTER).
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
ALTER PROCEDURE [dbo].[sp_GET_RemainingBalance] -- sp_AutoGenerateNumer 'tblTrainingBudgetMaster','TrainingBudgetNumber','2/1/2019'
	-- Add the parameters for the stored procedure here
	--@BalanceType NVARCHAR
 @BalanceType NVARCHAR(MAX),
 @EmpId NVARCHAR(MAX),
 @FinancialYearId NVARCHAR(MAX),
 @CompanyId NVARCHAR(MAX),
 @Type NVARCHAR(MAX)
AS
BEGIN
	
-->>Pre_Start
--SELECT    
	--CASE WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'IPD' THEN ISNULL(IPD,0)
	--WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'OPD' THEN ISNULL(OPD,0)
 
 --	WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'IPD' THEN ISNULL(IPD,0) - SUM(ISNULL(BLN.IPDBalance,0))
	--WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'OPD' THEN  ISNULL(OPD,0) - SUM(ISNULL(BLN.OPDBalance,0)) 
	
	--END AS RMBalance
	--FROM tblEmpGeneralInfo AS EGI 
	--LEFT JOIN (SELECT FinancialId,CompanyId,IPD,OPD FROM tblHRDecleration_Healthcare) AS DBL ON EGI.CompanyId = DBL.CompanyId
	--LEFT JOIN (SELECT RM.CompanyId,RM.EmpInfoId,RM.FinancialYearId,BL.ReimbursFromMasterId,PayableFrom,
	--CASE WHEN PayableFrom = 'IPD' THEN SUM(ISNULL(PaybleAmount,0)) +ISNULL(SUM(BL.AddvanceTK),0) ELSE 0 END AS IPDBalance,CASE WHEN PayableFrom = 'OPD' THEN ISNULL(SUM(ISNULL(PaybleAmount,0))   +ISNULL(SUM(BL.AddvanceTK),0)  ,0) ELSE 0 END AS OPDBalance
	--FROM tbl_billSettlement_Healthcare AS BL 
	--LEFT JOIN tbl_ReimbursmentFormMaster_HealthCare AS RM ON BL.ReimbursFromMasterId = RM.ReimbursFromMasterId
	 
 --   Where RM.Type=@Type
	--GROUP BY RM.CompanyId,RM.EmpInfoId,RM.FinancialYearId,BL.ReimbursFromMasterId,PayableFrom) AS BLN ON EGI.CompanyId = BLN.CompanyId AND EGI.EmpInfoId = BLN.EmpInfoId
	--WHERE EGI.EmployeeStatus = 'Active' AND EGI.CompanyId = @CompanyId  AND EGI.EmpInfoId = @EmpId AND DBL.FinancialId = @FinancialYearId
	--group by BLN.PayableFrom,IPD,OPD
--->>Pre_END

SELECT    
	CASE WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'IPD' THEN ISNULL(IPD,0)
WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'OPD' THEN ISNULL(OPD,0)
WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom = 'IPD' THEN ABS(ISNULL(IPD,0) - SUM(ISNULL(BLN.IPDBalance,0)))
WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom = 'OPD' THEN ABS(ISNULL(OPD,0) - SUM(ISNULL(BLN.OPDBalance,0)))
END AS RMBalance,
	
	 CASE WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'IPD' THEN ISNULL(IPD,0)
	WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'OPD' THEN ISNULL(OPD,0)
 
 	WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'IPD' THEN ISNULL(DBL.IPD,0)  
	WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'OPD' THEN  ISNULL(DBL.OPD,0)  
	--WHEN BLN.PayableFrom IS NOT NULL AND (@BalanceType = 'OPD' AND BLN.PayableFrom != 'OPD' ) THEN ISNULL(OPD,0)
	--WHEN BLN.PayableFrom IS NOT NULL AND (@BalanceType = 'IPD' AND BLN.PayableFrom != 'IPD' ) THEN ISNULL(IPD,0)
	END AS TotalBalance, 
	
	CASE WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'IPD' THEN ISNULL(IPD,0)
	WHEN BLN.PayableFrom IS NULL AND @BalanceType = 'OPD' THEN ISNULL(OPD,0)
 
 	WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'IPD' THEN  SUM(ISNULL(BLN.IPDBalance,0))
	WHEN BLN.PayableFrom IS NOT NULL AND BLN.PayableFrom  = 'OPD' THEN   SUM(ISNULL(BLN.OPDBalance,0)) 
	--WHEN BLN.PayableFrom IS NOT NULL AND (@BalanceType = 'OPD' AND BLN.PayableFrom != 'OPD' ) THEN ISNULL(OPD,0)
	--WHEN BLN.PayableFrom IS NOT NULL AND (@BalanceType = 'IPD' AND BLN.PayableFrom != 'IPD' ) THEN ISNULL(IPD,0)
	END AS TotalAvailedAmount
	FROM tblEmpGeneralInfo AS EGI 
	LEFT JOIN (SELECT FinancialId,CompanyId,IPD,OPD FROM tblHRDecleration_Healthcare) AS DBL ON EGI.CompanyId = DBL.CompanyId
	LEFT JOIN (	Select RM.CompanyId,RM.EmpInfoId,RM.FinancialYearId,BL.ReimbursFromMasterId,RM.Type AS PayableFrom,
	CASE WHEN Type = 'IPD' THEN SUM(BL.Amount) ELSE 0 END AS IPDBalance,
	CASE WHEN Type = 'OPD' THEN SUM(BL.Amount) ELSE 0 END AS OPDBalance 
	FROM tbl_ReimbursmentformClaimDetails_HC BL
	LEFT JOIN tbl_ReimbursmentFormMaster_HealthCare RM ON BL.ReimbursFromMasterId= RM.ReimbursFromMasterId

	left JOIN (SELECT ReimbursFromMasterId,MAX(Version)MaxVer FROM dbo.tblReimbursementSelfAppLog  GROUP BY ReimbursFromMasterId) AS CELog ON CELog.ReimbursFromMasterId= RM.ReimbursFromMasterId
	left JOIN dbo.tblReimbursementSelfAppLog ON tblReimbursementSelfAppLog.ReimbursFromMasterId = RM.ReimbursFromMasterId  and    Version=CELog.MaxVer
    Where tblReimbursementSelfAppLog.ActionStatus is not null and  tblReimbursementSelfAppLog.ActionStatus NOT IN ('Draft', 'Drafted','Review','Return','Rejected') AND ISNULL(RM.ActionStatus,'') NOT IN ('Draft','Review','Rejected') AND RM.Type=@Type and RM.FinancialYearId=@FinancialYearId
	GROUP BY RM.CompanyId,RM.EmpInfoId,RM.FinancialYearId,BL.ReimbursFromMasterId,Type) AS BLN ON EGI.CompanyId = BLN.CompanyId AND EGI.EmpInfoId = BLN.EmpInfoId
	WHERE   EGI.CompanyId = @CompanyId  AND EGI.EmpInfoId = @EmpId AND DBL.FinancialId = @FinancialYearId
	group by BLN.PayableFrom,IPD,OPD


	--- previous line ->
	-- Where RM.ActionStatus !='Draft' AND RM.Type=@Type and RM.FinancialYearId=@FinancialYearId

	--Changes-->
	--Where RM.ActionStatus NOT IN ('Draft','Review') AND RM.Type=@Type and RM.FinancialYearId=@FinancialYearId

END
GO

