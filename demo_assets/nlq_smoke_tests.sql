-- nlq_smoke_tests.sql: medical_pharmacy_claims_experience (Databricks SQL)
-- One banner per NLQ (NLQ 1 to NLQ 8) plus checks. The NLQs were RECONSTRUCTED on 2026-11-26 from the
-- AtScale SML model (metrics, calculations, dimensions) and the Power BI model.bim it was converted from;
-- the repo had no NLQs. The owner should confirm or replace them.
-- Each query is the SQL a semantic layer should generate for the question, written against the RAW
-- tables and following the SML metric definitions exactly (rates are ratios of sums; cross-table
-- totals are summed per table first, then added).
--
-- Names: LITERAL fully-qualified names, se_library.medical_pharmacy_claims.<table>, as provided by the SE.
-- Paste into a Databricks SQL editor or notebook and run as is; no substitution needed.
--
-- EXECUTED 2026-11-28 against Databricks (read-only, one statement at a time; the session variables resolved
-- to Period Range 'Jan 2023 - Dec 2025', runout 3): all 12 queries returned rows and every shape check in the
-- Expect: lines holds. There is no deployed model to compare with, so the numbers are not verified against
-- AtScale. Findings: only ONE Period Range x runout pair exists today, so the scenario filter does not change
-- totals yet; dim_lob has two lob_id values labelled 'Commercial' (NLQ 2 returns two Commercial rows); the
-- claimants fact has NULL anchordate. Headline values: Rx PMPM net paid 112.65 (specialty 51.5%); generic
-- share of Rx allowed 50.0% (Q1 2023) falling each quarter; IP admits/1,000 122.8 / 124.0 / 126.1 (2023-25).
--
-- Scenario filter (READ FIRST): every fact table holds one full copy of its rows per Period Range x
-- runout scenario. Every query below filters both through two session variables. By default they pick
-- the scenario with the latest anchor date on the member-month table; run CHECK 0 to see the options and
-- override with, for example:  SET VAR v_period_range = '<label>';  SET VAR v_runout = 3;
-- Time: there is no fixed "current month"; "by month" means every month-end of the chosen Period Range.
-- Requires Databricks SQL session variables (DBR 14.1+ / current SQL warehouses).

DECLARE OR REPLACE VARIABLE v_period_range STRING;
DECLARE OR REPLACE VARIABLE v_runout BIGINT;
SET VAR (v_period_range, v_runout) = (
  SELECT periodrange, runout
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg
  GROUP BY periodrange, runout
  ORDER BY MAX(anchordate) DESC, periodrange, runout
  LIMIT 1
);
SELECT v_period_range AS period_range_used, v_runout AS runout_used;

-- ============================================================
-- CHECK 0: Period Range x runout scenarios per fact (why every query filters both).
-- Expect: the same (periodrange, runout) pairs on each fact, each with its own anchordate; summing
--         without the filter would multiply totals by the number of pairs.
-- ============================================================
SELECT 'fact_mbrmonth_ca_agg' AS fact, periodrange, runout, MIN(anchordate) AS anchordate, COUNT(*) AS row_cnt,
       SUM(membershipmonth) AS member_months
FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg GROUP BY periodrange, runout
UNION ALL
SELECT 'fact_claim_medical_ipa_ca_agg', periodrange, runout, MIN(anchordate), COUNT(*), SUM(allowedamount)
FROM se_library.medical_pharmacy_claims.fact_claim_medical_ipa_ca_agg GROUP BY periodrange, runout
UNION ALL
SELECT 'fact_pharmclaim_ca_agg', periodrange, runout, MIN(anchordate), COUNT(*), SUM(netpaidamount)
FROM se_library.medical_pharmacy_claims.fact_pharmclaim_ca_agg GROUP BY periodrange, runout
UNION ALL
SELECT 'fact_claim_medical_claimants_ca_agg', periodrange, runout, NULL, COUNT(*),
       SUM(CASE WHEN claimants_flag = 1 THEN claimant_count END)
FROM se_library.medical_pharmacy_claims.fact_claim_medical_claimants_ca_agg GROUP BY periodrange, runout
ORDER BY fact, periodrange, runout;

-- ============================================================
-- NLQ 1: "What are our medical allowed and net paid PMPM by month?"
-- Metrics: Total_AllowedAmount_Medical = IP + OP + Prof allowed (each table summed separately);
--          Total_NetpaidAmount_Medical likewise; Total_MemberMonth_Medical = SUM(membershipmonth) where
--          dim_mbrshp_covrg.med_ind = 'Y' and dim_prod.prod_typ_cd <> 'Drug';
--          Total_PMPMAllowed_Medical / Total_PMPMNetPaid_Medical = cost / medical member months.
-- Month: incurredmonthenddayid (claims) and monthenddayid (members) = bridge_date_ca.asofmonthenddayid.
-- Expect: one row per month-end of the chosen Period Range; net_paid_pmpm < allowed_pmpm in every row;
--         no numbers available (not run).
-- ============================================================
WITH mm AS (
  SELECT m.monthenddayid AS month_id, SUM(m.membershipmonth) AS medical_member_months
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg m
  JOIN se_library.medical_pharmacy_claims.dim_mbrshp_covrg c ON c.mbrshp_covrg_id = m.membershipcoverageid
  LEFT JOIN se_library.medical_pharmacy_claims.dim_prod p ON p.prod_id = m.productid
  WHERE m.periodrange = v_period_range AND m.runout = v_runout
    AND c.med_ind = 'Y' AND COALESCE(p.prod_typ_cd, '') <> 'Drug'
  GROUP BY m.monthenddayid
),
claims AS (
  SELECT incurredmonthenddayid AS month_id, SUM(allowedamount) AS allowed, SUM(netpaidamount) AS net_paid
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_ipa_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout GROUP BY incurredmonthenddayid
  UNION ALL
  SELECT incurredmonthenddayid, SUM(allowedamount), SUM(netpaidamount)
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_out_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout GROUP BY incurredmonthenddayid
  UNION ALL
  SELECT incurredmonthenddayid, SUM(allowedamount), SUM(netpaidamount)
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_prof_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout GROUP BY incurredmonthenddayid
),
c AS (SELECT month_id, SUM(allowed) AS medical_allowed, SUM(net_paid) AS medical_net_paid FROM claims GROUP BY month_id)
SELECT d.asofmonthenddate AS month_end,
       c.medical_allowed, c.medical_net_paid, mm.medical_member_months,
       c.medical_allowed  / NULLIF(mm.medical_member_months, 0) AS medical_pmpm_allowed,
       c.medical_net_paid / NULLIF(mm.medical_member_months, 0) AS medical_pmpm_net_paid
FROM se_library.medical_pharmacy_claims.bridge_date_ca d
JOIN mm ON mm.month_id = d.asofmonthenddayid
LEFT JOIN c ON c.month_id = d.asofmonthenddayid
ORDER BY month_end;

-- ============================================================
-- NLQ 2: "How does medical allowed PMPM split across inpatient, outpatient and professional care,
--         by line of business?"
-- Metrics: Total_PMPMIPAAllowed_Medical, Total_PMPMOUTAllowed_Medical, Total_PMPMPROFAllowed_Medical,
--          Total_PMPMAllowed_Medical (each = allowed / medical member months). Line of business joins
--          lineofbusinessid -> dim_lob.lob_id on the claims tables AND on the member-month table.
-- Expect: one row per line of business; ip + op + prof PMPM = total PMPM (to rounding). Not run.
-- ============================================================
WITH mm AS (
  SELECT m.lineofbusinessid, SUM(m.membershipmonth) AS medical_member_months
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg m
  JOIN se_library.medical_pharmacy_claims.dim_mbrshp_covrg c ON c.mbrshp_covrg_id = m.membershipcoverageid
  LEFT JOIN se_library.medical_pharmacy_claims.dim_prod p ON p.prod_id = m.productid
  WHERE m.periodrange = v_period_range AND m.runout = v_runout
    AND c.med_ind = 'Y' AND COALESCE(p.prod_typ_cd, '') <> 'Drug'
  GROUP BY m.lineofbusinessid
),
ip AS (SELECT lineofbusinessid, SUM(allowedamount) AS allowed FROM se_library.medical_pharmacy_claims.fact_claim_medical_ipa_ca_agg
       WHERE periodrange = v_period_range AND runout = v_runout GROUP BY lineofbusinessid),
op AS (SELECT lineofbusinessid, SUM(allowedamount) AS allowed FROM se_library.medical_pharmacy_claims.fact_claim_medical_out_ca_agg
       WHERE periodrange = v_period_range AND runout = v_runout GROUP BY lineofbusinessid),
pr AS (SELECT lineofbusinessid, SUM(allowedamount) AS allowed FROM se_library.medical_pharmacy_claims.fact_claim_medical_prof_ca_agg
       WHERE periodrange = v_period_range AND runout = v_runout GROUP BY lineofbusinessid)
SELECT l.lob_nm AS line_of_business,
       mm.medical_member_months,
       ip.allowed / NULLIF(mm.medical_member_months, 0) AS ip_pmpm_allowed,
       op.allowed / NULLIF(mm.medical_member_months, 0) AS op_pmpm_allowed,
       pr.allowed / NULLIF(mm.medical_member_months, 0) AS prof_pmpm_allowed,
       (COALESCE(ip.allowed, 0) + COALESCE(op.allowed, 0) + COALESCE(pr.allowed, 0))
         / NULLIF(mm.medical_member_months, 0) AS medical_pmpm_allowed
FROM mm
JOIN se_library.medical_pharmacy_claims.dim_lob l ON l.lob_id = mm.lineofbusinessid
LEFT JOIN ip ON ip.lineofbusinessid = mm.lineofbusinessid
LEFT JOIN op ON op.lineofbusinessid = mm.lineofbusinessid
LEFT JOIN pr ON pr.lineofbusinessid = mm.lineofbusinessid
ORDER BY medical_pmpm_allowed DESC;

-- ============================================================
-- NLQ 3: "What are inpatient admits per 1,000, average length of stay and allowed cost per admit,
--         by year?"
-- Metrics: Total_YearlyAdmitsPerK_Medical = admits * 12000 / medical member months;
--          Total_ALOS_Medical = SUM(admissiondaycount) / SUM(admitcount);
--          Total_AdmitsUnitCostAllowed_Medical = SUM(allowedamount) / SUM(admitcount), on the IP table.
-- Year: year(bridge_date_ca.asofmonthenddate), the SML Year level.
-- Expect: one row per incurred year in the Period Range (first/last years may be partial; per-1,000 is
--         annualized so partial years stay comparable). Not run.
-- ============================================================
WITH mm AS (
  SELECT year(d.asofmonthenddate) AS yr, SUM(m.membershipmonth) AS medical_member_months
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg m
  JOIN se_library.medical_pharmacy_claims.bridge_date_ca d ON d.asofmonthenddayid = m.monthenddayid
  JOIN se_library.medical_pharmacy_claims.dim_mbrshp_covrg c ON c.mbrshp_covrg_id = m.membershipcoverageid
  LEFT JOIN se_library.medical_pharmacy_claims.dim_prod p ON p.prod_id = m.productid
  WHERE m.periodrange = v_period_range AND m.runout = v_runout
    AND c.med_ind = 'Y' AND COALESCE(p.prod_typ_cd, '') <> 'Drug'
  GROUP BY year(d.asofmonthenddate)
),
ip AS (
  SELECT year(d.asofmonthenddate) AS yr, SUM(f.admitcount) AS admits, SUM(f.admissiondaycount) AS days,
         SUM(f.allowedamount) AS allowed
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_ipa_ca_agg f
  JOIN se_library.medical_pharmacy_claims.bridge_date_ca d ON d.asofmonthenddayid = f.incurredmonthenddayid
  WHERE f.periodrange = v_period_range AND f.runout = v_runout
  GROUP BY year(d.asofmonthenddate)
)
SELECT mm.yr AS incurred_year, ip.admits, ip.days, mm.medical_member_months,
       ip.admits * 12000 / NULLIF(mm.medical_member_months, 0) AS admits_per_1000,
       ip.days / NULLIF(ip.admits, 0)                           AS alos_days,
       ip.allowed / NULLIF(ip.admits, 0)                        AS allowed_per_admit
FROM mm LEFT JOIN ip ON ip.yr = mm.yr
ORDER BY incurred_year;

-- ============================================================
-- NLQ 4: "How many ER visits per 1,000 members did we have each month, and what was the allowed cost
--         per ER visit?"
-- Definition: ER = outpatient table rows with dim_maj_svc_cat.maj_svc_cat_cd = 'OEMR' (as every ER
--             metric in the model filters). Total_ERVisitsPerK_Medical = ER visits * 12000 / medical
--             member months; Total_ERVisitUnitperERCostAllowed_Medical = ER allowed / ER visits.
-- Expect: one row per month-end of the Period Range with ER visits, ER visits per 1,000 (annualized)
--         and allowed per ER visit; if OEMR returns no rows, check the code values in
--         dim_maj_svc_cat (CHECK B). Not run.
-- ============================================================
WITH mm AS (
  SELECT m.monthenddayid AS month_id, SUM(m.membershipmonth) AS medical_member_months
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg m
  JOIN se_library.medical_pharmacy_claims.dim_mbrshp_covrg c ON c.mbrshp_covrg_id = m.membershipcoverageid
  LEFT JOIN se_library.medical_pharmacy_claims.dim_prod p ON p.prod_id = m.productid
  WHERE m.periodrange = v_period_range AND m.runout = v_runout
    AND c.med_ind = 'Y' AND COALESCE(p.prod_typ_cd, '') <> 'Drug'
  GROUP BY m.monthenddayid
),
er AS (
  SELECT f.incurredmonthenddayid AS month_id, SUM(f.visitcount) AS er_visits, SUM(f.allowedamount) AS er_allowed
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_out_ca_agg f
  JOIN se_library.medical_pharmacy_claims.dim_maj_svc_cat s ON s.maj_svc_cat_id = f.majorservicecategoryid
  WHERE f.periodrange = v_period_range AND f.runout = v_runout AND s.maj_svc_cat_cd = 'OEMR'
  GROUP BY f.incurredmonthenddayid
)
SELECT d.asofmonthenddate AS month_end, er.er_visits, er.er_allowed, mm.medical_member_months,
       er.er_visits * 12000 / NULLIF(mm.medical_member_months, 0) AS er_visits_per_1000,
       er.er_allowed / NULLIF(er.er_visits, 0)                    AS allowed_per_er_visit
FROM se_library.medical_pharmacy_claims.bridge_date_ca d
JOIN mm ON mm.month_id = d.asofmonthenddayid
LEFT JOIN er ON er.month_id = d.asofmonthenddayid
ORDER BY month_end;

-- ============================================================
-- NLQ 5: "Which 10 accounts have the highest share of medical net paid going to high-cost claimants?"
-- Definition: HCC = highcostclaimant (dim_cost_rng.cost_rng_id) IN (6..11), as the model's
--             Total_HCCNetpaidAmount_Medical and Total_HCCClaimants_Medical hard-code it.
--             Share = HCC net paid / Total_NetpaidAmount_Medical (composed; no single SML metric).
-- Expect: 10 rows ranked by hcc_share_of_net_paid (0-1); small accounts may show very high shares from
--         one claimant, so read hcc_claimants alongside. Not run.
-- ============================================================
WITH paid AS (
  SELECT accountid, highcostclaimant, netpaidamount
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_ipa_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout
  UNION ALL
  SELECT accountid, highcostclaimant, netpaidamount
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_out_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout
  UNION ALL
  SELECT accountid, highcostclaimant, netpaidamount
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_prof_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout
),
acct AS (
  SELECT accountid,
         SUM(CASE WHEN highcostclaimant IN (6, 7, 8, 9, 10, 11) THEN netpaidamount END) AS hcc_net_paid,
         SUM(netpaidamount) AS medical_net_paid
  FROM paid GROUP BY accountid
),
hccc AS (
  SELECT accountid, SUM(claimant_count) AS hcc_claimants
  FROM se_library.medical_pharmacy_claims.fact_claim_medical_claimants_ca_agg
  WHERE periodrange = v_period_range AND runout = v_runout
    AND claimants_flag = 1 AND highcostclaimant IN (6, 7, 8, 9, 10, 11)
  GROUP BY accountid
)
SELECT a.acct_id, a.acct_nm AS account, x.hcc_net_paid, x.medical_net_paid,
       x.hcc_net_paid / NULLIF(x.medical_net_paid, 0) AS hcc_share_of_net_paid,
       h.hcc_claimants
FROM acct x
JOIN se_library.medical_pharmacy_claims.dim_acct a ON a.acct_id = x.accountid
LEFT JOIN hccc h ON h.accountid = x.accountid
ORDER BY hcc_share_of_net_paid DESC NULLS LAST
LIMIT 10;

-- ============================================================
-- NLQ 6: "What is our pharmacy net paid PMPM, and how much of it comes from specialty drugs, retail and
--         mail order?"
-- Metrics: Total_PMPMNetPaid_Pharmacy = SUM(netpaidamount) / pharmacy member months
--          (Total_MemberMonth_Pharmacy = SUM(membershipmonth) where dim_mbrshp_covrg.drug_ind = 'Y');
--          Total_SpecialtyNetPaid_Pharmacy: dim_drug.spclty_drug_ind = 'Yes';
--          Total_RetailNetPaid_Pharmacy / Total_MailNetPaid_Pharmacy: dim_drug_hndlg_prfl.mail_ord_typ_nm
--          = 'Retail' / 'Mail Order'.
-- Expect: one row; specialty, retail and mail-order shares between 0 and 1; retail + mail order may be
--         under 1 if other channels exist. Not run.
-- ============================================================
WITH rx AS (
  SELECT SUM(f.netpaidamount) AS rx_net_paid,
         SUM(CASE WHEN dr.spclty_drug_ind = 'Yes' THEN f.netpaidamount END)          AS specialty_net_paid,
         SUM(CASE WHEN h.mail_ord_typ_nm = 'Retail' THEN f.netpaidamount END)       AS retail_net_paid,
         SUM(CASE WHEN h.mail_ord_typ_nm = 'Mail Order' THEN f.netpaidamount END)   AS mail_order_net_paid
  FROM se_library.medical_pharmacy_claims.fact_pharmclaim_ca_agg f
  LEFT JOIN se_library.medical_pharmacy_claims.dim_drug dr ON dr.drug_id = f.drugid
  LEFT JOIN se_library.medical_pharmacy_claims.dim_drug_hndlg_prfl h ON h.drug_hndlg_prfl_id = f.drughandlingprofileid
  WHERE f.periodrange = v_period_range AND f.runout = v_runout
),
mm AS (
  SELECT SUM(m.membershipmonth) AS pharmacy_member_months
  FROM se_library.medical_pharmacy_claims.fact_mbrmonth_ca_agg m
  JOIN se_library.medical_pharmacy_claims.dim_mbrshp_covrg c ON c.mbrshp_covrg_id = m.membershipcoverageid
  WHERE m.periodrange = v_period_range AND m.runout = v_runout AND c.drug_ind = 'Y'
)
SELECT rx.rx_net_paid, mm.pharmacy_member_months,
       rx.rx_net_paid / NULLIF(mm.pharmacy_member_months, 0)        AS rx_pmpm_net_paid,
       rx.specialty_net_paid / NULLIF(mm.pharmacy_member_months, 0) AS specialty_pmpm_net_paid,
       rx.specialty_net_paid / NULLIF(rx.rx_net_paid, 0)            AS specialty_share,
       rx.retail_net_paid / NULLIF(rx.rx_net_paid, 0)               AS retail_share,
       rx.mail_order_net_paid / NULLIF(rx.rx_net_paid, 0)           AS mail_order_share
FROM rx CROSS JOIN mm;

-- ============================================================
-- NLQ 7: "What share of pharmacy allowed amount is generic, and what is the allowed cost per script,
--         by quarter?"
-- Metrics: Generic_Dispense%_AllowedAmount_Pharmacy = allowed where
--          dim_drug_hndlg_prfl.frmlry_drug_typ_nm = 'Generic' / allowed (a spend share);
--          Total_ScriptsUnitCostAllowed_Pharmacy = SUM(providerallowedamount) / SUM(weightedclaims).
-- Quarter: the SML Quarter level, concat('Q', quarter, ' ', year) of the filled month.
-- Expect: one row per filled quarter in the Period Range, generic_share_of_allowed between 0 and 1.
--         Not run.
-- ============================================================
SELECT year(d.asofmonthenddate) * 10 + quarter(d.asofmonthenddate)                      AS quarter_key,
       concat('Q', quarter(d.asofmonthenddate), ' ', year(d.asofmonthenddate))            AS quarter_name,
       SUM(f.providerallowedamount)                                                       AS rx_allowed,
       SUM(f.weightedclaims)                                                              AS rx_scripts,
       SUM(CASE WHEN h.frmlry_drug_typ_nm = 'Generic' THEN f.providerallowedamount END)
         / NULLIF(SUM(f.providerallowedamount), 0)                                        AS generic_share_of_allowed,
       SUM(f.providerallowedamount) / NULLIF(SUM(f.weightedclaims), 0)                    AS allowed_per_script
FROM se_library.medical_pharmacy_claims.fact_pharmclaim_ca_agg f
JOIN se_library.medical_pharmacy_claims.bridge_date_ca d ON d.asofmonthenddayid = f.filledmonthendid
LEFT JOIN se_library.medical_pharmacy_claims.dim_drug_hndlg_prfl h ON h.drug_hndlg_prfl_id = f.drughandlingprofileid
WHERE f.periodrange = v_period_range AND f.runout = v_runout
GROUP BY 1, 2
ORDER BY quarter_key;

-- ============================================================
-- NLQ 8: "Which diagnosis categories (CCSR body systems) have the most claimants, and what share of
--         diagnosed claimants does each represent?"
-- Metrics: Total_CCSRL1Claimants_Medical = SUM(claimant_count) WHERE ccsrl1_flag = 1;
--          CCSRL1_PrevalenceRate% = category claimants / claimants across all CCSR Diagnosis Disease
--          categories (bdy_sys_cat_desc). Claimants are whole-period counts keyed by anchor date.
-- Expect: one row per CCSR category, sorted descending; prevalence shares add to 1; the claimant counts
--         add to more than the unique claimant total (members with several conditions). Not run.
-- ============================================================
SELECT cc.bdy_sys_cat_desc AS ccsr_category,
       SUM(f.claimant_count) AS ccsr_l1_claimants,
       SUM(f.claimant_count) / NULLIF(SUM(SUM(f.claimant_count)) OVER (), 0) AS prevalence_share
FROM se_library.medical_pharmacy_claims.fact_claim_medical_claimants_ca_agg f
JOIN se_library.medical_pharmacy_claims.dim_ccsr cc ON cc.diag_rank = f.ccsrdiagrk
WHERE f.periodrange = v_period_range AND f.runout = v_runout AND f.ccsrl1_flag = 1
GROUP BY cc.bdy_sys_cat_desc
ORDER BY ccsr_l1_claimants DESC;

-- ============================================================
-- CHECK A: unique claimants vs the sum of CCSR claimants (row-flag design).
-- Expect: ccsr_l1_claimant_rows_sum >= unique_claimants; all_rows_sum larger than both (never use it).
-- ============================================================
SELECT SUM(CASE WHEN claimants_flag = 1 THEN claimant_count END) AS unique_claimants,
       SUM(CASE WHEN ccsrl1_flag = 1 THEN claimant_count END)    AS ccsr_l1_claimant_rows_sum,
       SUM(claimant_count)                                        AS all_rows_sum
FROM se_library.medical_pharmacy_claims.fact_claim_medical_claimants_ca_agg
WHERE periodrange = v_period_range AND runout = v_runout;

-- ============================================================
-- CHECK B: lookup values the model hard-codes (HCC band ids, ER code, network code, channels).
-- Expect: cost_rng_id 6-11 have cost_rng_cat_nm 'HCC' (4-5 pre-HCC, 2-3 non-HCC); 'OEMR' exists in
--         dim_maj_svc_cat; 'INN' in dim_contr_sta; 'Retail' and 'Mail Order' in dim_drug_hndlg_prfl;
--         relationship_id 2 = subscriber; gendercodeid 1 = female.
-- ============================================================
SELECT 'dim_cost_rng' AS lookup, CAST(cost_rng_id AS STRING) AS code, cost_rng_cat_nm AS label, cost_rng_nm AS detail
FROM se_library.medical_pharmacy_claims.dim_cost_rng
UNION ALL SELECT 'dim_maj_svc_cat', maj_svc_cat_cd, maj_svc_cat_desc, servicecategorytype
FROM se_library.medical_pharmacy_claims.dim_maj_svc_cat WHERE maj_svc_cat_cd = 'OEMR'
UNION ALL SELECT 'dim_contr_sta', contr_sta_cd, contr_sta_desc, NULL FROM se_library.medical_pharmacy_claims.dim_contr_sta
UNION ALL SELECT DISTINCT 'dim_drug_hndlg_prfl', mail_ord_typ_nm, frmlry_drug_typ_nm, frmlry_ind
FROM se_library.medical_pharmacy_claims.dim_drug_hndlg_prfl
UNION ALL SELECT 'dim_relation_code', CAST(relationship_id AS STRING), relationshipname, NULL
FROM se_library.medical_pharmacy_claims.dim_relation_code
UNION ALL SELECT 'dim_gender_code', CAST(gendercodeid AS STRING), gender, gendercodename
FROM se_library.medical_pharmacy_claims.dim_gender_code
ORDER BY lookup, code;
