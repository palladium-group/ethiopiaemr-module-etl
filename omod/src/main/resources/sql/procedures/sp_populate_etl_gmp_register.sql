CREATE PROCEDURE sp_populate_etl_gmp_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- GMP and <5 years Nutrition Screening Register (paper form #16, A3).
  --
  -- There is NO dedicated GMP register form in the content package (report gap
  -- analysis, section 9), so the register is assembled ACROSS three nutrition
  -- form families:
  --   * NUT  "Nutrition"                          d2e964c9-c546-4444-8fca-5179a22c8b31
  --   * CNA  "Child Nutritional Assessment Form"  e15d8668-d298-4981-aca0-cee40e2ccd4a
  --   * IMAM "IMAM Program"                       532ae9c8-9b95-4b7f-b22e-9fffe0810d7c
  --
  -- ROW GRAIN: one row per CHILD (patient), NOT per encounter. The paper form
  -- is a month GRID — each child occupies one printed line and every visit
  -- lands in a positional monthly cell — so the register is flattened to one
  -- wide row per child.
  --
  -- SLOT ANCHOR: the Ethiopian-calendar MONTH of the visit (Hamle=1 .. Sene=12,
  -- per the printed Ham/Neh/Mesk/…/Sen header) crossed with the register YEAR
  -- band. The Year 1 band is anchored on the EC year of the child's FIRST
  -- qualifying visit; the following EC year is Year 2. Visits outside that
  -- two-year window are not slotted, since one register page follows a child
  -- for 24 months.
  --
  -- NOTE ON THE EC MONTH: the printed header starts at Hamle, but Hamle is EC
  -- month 11 (the EC year starts at Meskerem = month 1). The slot index used
  -- here is the EC month NUMBER 1..12 (Meskerem..Nehase truncated), i.e. the
  -- natural EC calendar order; the report/template labels each slot with its EC
  -- month name so the printed order is preserved in the layout layer rather
  -- than being baked into the storage. Pagume (EC month 13) is folded into
  -- month 12 (Nehase) since the paper grid has only twelve monthly cells.
  --
  -- AGE SCOPE: children under 5 years (age < 60 months) at the visit date.
  -- Children with no recorded birthdate are excluded, since neither their age
  -- nor their GMP/screening eligibility can be established.
  --
  -- Each slot holds a compact '|'-separated payload rather than a column per
  -- sub-row, because a column-per-sub-row layout would need ~380 columns:
  --   GMP  slot: day|ageMonths|weight|weightForAgeCode
  --   SCR  slot: day|ageMonths|weight|heightLength|muac|oedema|classification|heightForAge|devMilestone
  --   TAAC slot: day|ageMonths|breastfeeding|initiationCF|complementaryFeeding|feedingSickChild|careChildDev
  -- The report SQL splits these back into the printed sub-rows.
  --
  -- Paper columns with no source field anywhere in the package are not modeled
  -- here and are emitted as constant NULL by the report SQL: col 7
  -- (Woreda/Kebele), col 8 (Gott/Ketena) and col 9 (PSNP beneficiary).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  -- source forms
  DECLARE f_nut            INT;  -- Nutrition                         d2e964c9-…
  DECLARE f_cna            INT;  -- Child Nutritional Assessment Form e15d8668-…
  DECLARE f_imam           INT;  -- IMAM Program                      532ae9c8-…
  DECLARE f_epi            INT;  -- EPI (mother's name only)          60f7b754-…
  DECLARE f_iic            INT;  -- Infant Immunization Card (mother) 9d7c16d2-…
  -- anthropometry concepts (shared across forms)
  DECLARE c_weight         INT;  -- Weight                            5089
  DECLARE c_height         INT;  -- Length/Height                     5090
  DECLARE c_length         INT;  -- Length (if under 2 years, IMAM)   163554
  DECLARE c_muac_imam      INT;  -- MUAC (IMAM)                       1343
  DECLARE c_muac_cna       INT;  -- MUAC (CNA)                        aae2be11-…
  -- classification concepts
  DECLARE c_nut_status     INT;  -- Nutritional Status (Nutrition)    175725ec-…
  DECLARE c_imam_indicator INT;  -- Indicator (IMAM)                  e1a2b3c4-…
  DECLARE c_edema_grade    INT;  -- Edema Grade (CNA)                 8b3c4d5e-…
  DECLARE c_wfl_h          INT;  -- Weight for Length/Height (CNA)    04e858be-…
  -- counselling concepts
  DECLARE c_bf_6m          INT;  -- Only Breast Feeding for 6 Months  36d82355-…
  DECLARE c_bf_light_food  INT;  -- Breast Feeding and Light Food     5f607182-…
  DECLARE c_nut_counsel    INT;  -- Nutritional Counseling (CNA)      90ca0ec4-…
  -- action concepts
  DECLARE c_imam_admitted  INT;  -- Admitted to (IMAM)                e2a3b4c5-…
  DECLARE c_imam_discharge INT;  -- Discharge (IMAM)                  e4a5b6c7-…
  DECLARE c_nut_interven   INT;  -- Nutritional Intervention (CNA)    2fe89e0f-…
  -- mother's name
  DECLARE c_mother_name    INT;  -- Name of Mother (EPI / IIC)        8b2c3d4e-…
  -- answers
  DECLARE a_yes            INT;  -- Yes                               1065
  DECLARE a_normal         INT;  -- Normal                            1115
  DECLARE a_moderate       INT;  -- Moderate                          1499
  DECLARE a_severe         INT;  -- Severe                            1500
  DECLARE a_mild           INT;  -- Mild                              1498
  DECLARE a_imam_normal    INT;  -- IMAM Indicator: Normal            f1a2b3c4-…502
  DECLARE a_imam_mam       INT;  -- IMAM Indicator: MAM               f1a2b3c4-…503
  DECLARE a_imam_sam       INT;  -- IMAM Indicator: SAM               f1a2b3c4-…504
  DECLARE a_imam_sc        INT;  -- Admitted to: SC, SAM              f2a3b4c5-…507
  DECLARE a_imam_otp       INT;  -- Admitted to: OTP                  f2a3b4c5-…508
  DECLARE a_imam_refer     INT;  -- Discharge: Refer to Hospital      f4a5b6c7-…523

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing GMP register", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_nut  FROM form WHERE uuid = 'd2e964c9-c546-4444-8fca-5179a22c8b31' LIMIT 1;
  SELECT form_id INTO f_cna  FROM form WHERE uuid = 'e15d8668-d298-4981-aca0-cee40e2ccd4a' LIMIT 1;
  SELECT form_id INTO f_imam FROM form WHERE uuid = '532ae9c8-9b95-4b7f-b22e-9fffe0810d7c' LIMIT 1;
  SELECT form_id INTO f_epi  FROM form WHERE uuid = '60f7b754-63e4-4ca9-8bd3-09abb1978c14' LIMIT 1;
  SELECT form_id INTO f_iic  FROM form WHERE uuid = '9d7c16d2-6808-4b4a-b192-a2073bc2a9e7' LIMIT 1;

  -- Guard: the register has no dedicated form of its own, so it is scoped to
  -- the three nutrition source forms. If NONE of them is installed the register
  -- cannot be built at all; the run is skipped and logged.
  -- Individual missing forms are tolerated (that family simply contributes no
  -- visits), since a tenant may deploy only a subset. The EPI / Infant
  -- Immunization Card forms are a lookup for the mother's name only and are
  -- never required.
  IF f_nut IS NULL AND f_cna IS NULL AND f_imam IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_gmp_register', 'skipped', 'none of the GMP source forms (Nutrition d2e964c9-…, Child Nutritional Assessment Form e15d8668-…, IMAM Program 532ae9c8-…) found in form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_weight         FROM concept WHERE uuid = '5089AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_height         FROM concept WHERE uuid = '5090AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_length         FROM concept WHERE uuid = '163554AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_muac_imam      FROM concept WHERE uuid = '1343AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_muac_cna       FROM concept WHERE uuid = 'aae2be11-0e07-497d-8e7c-a5b74fbd7cb0' LIMIT 1;
  SELECT concept_id INTO c_nut_status     FROM concept WHERE uuid = '175725ec-c390-52b2-a3e2-cc8490a0f8b1' LIMIT 1;
  SELECT concept_id INTO c_imam_indicator FROM concept WHERE uuid = 'e1a2b3c4-d5e6-47f8-89a0-b1c2d3e4f501' LIMIT 1;
  SELECT concept_id INTO c_edema_grade    FROM concept WHERE uuid = '8b3c4d5e-6f70-8901-bcde-f23456789222' LIMIT 1;
  SELECT concept_id INTO c_wfl_h          FROM concept WHERE uuid = '04e858be-7bd2-4180-80fd-47d2fc8a0027' LIMIT 1;
  SELECT concept_id INTO c_bf_6m          FROM concept WHERE uuid = '36d82355-9c8b-495f-aab9-186a7af90537' LIMIT 1;
  SELECT concept_id INTO c_bf_light_food  FROM concept WHERE uuid = '5f607182-93a4-bcde-f506-718293a4bcde' LIMIT 1;
  SELECT concept_id INTO c_nut_counsel    FROM concept WHERE uuid = '90ca0ec4-a4e8-4160-aacd-1cbeb34ce061' LIMIT 1;
  SELECT concept_id INTO c_imam_admitted  FROM concept WHERE uuid = 'e2a3b4c5-d6e7-48f9-9ab1-c2d3e4f5a506' LIMIT 1;
  SELECT concept_id INTO c_imam_discharge FROM concept WHERE uuid = 'e4a5b6c7-d8e9-4a0b-bc23-d4e5f6a7c521' LIMIT 1;
  SELECT concept_id INTO c_nut_interven   FROM concept WHERE uuid = '2fe89e0f-da97-4ff6-804a-fdfe1e71df3a' LIMIT 1;
  SELECT concept_id INTO c_mother_name    FROM concept WHERE uuid = '8b2c3d4e-5f60-7890-1234-567890abcde1' LIMIT 1;

  SELECT concept_id INTO a_yes            FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_normal         FROM concept WHERE uuid = '1115AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_moderate       FROM concept WHERE uuid = '1499AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_severe         FROM concept WHERE uuid = '1500AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_mild           FROM concept WHERE uuid = '1498AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_imam_normal    FROM concept WHERE uuid = 'f1a2b3c4-d5e6-47f8-89a0-b1c2d3e4f502' LIMIT 1;
  SELECT concept_id INTO a_imam_mam       FROM concept WHERE uuid = 'f1a2b3c4-d5e6-47f8-89a0-b1c2d3e4f503' LIMIT 1;
  SELECT concept_id INTO a_imam_sam       FROM concept WHERE uuid = 'f1a2b3c4-d5e6-47f8-89a0-b1c2d3e4f504' LIMIT 1;
  SELECT concept_id INTO a_imam_sc        FROM concept WHERE uuid = 'f2a3b4c5-d6e7-48f9-9ab1-c2d3e4f5a507' LIMIT 1;
  SELECT concept_id INTO a_imam_otp       FROM concept WHERE uuid = 'f2a3b4c5-d6e7-48f9-9ab1-c2d3e4f5a508' LIMIT 1;
  SELECT concept_id INTO a_imam_refer     FROM concept WHERE uuid = 'f4a5b6c7-d8e9-4a0b-bc23-d4e5f6a7c523' LIMIT 1;

  -- Default any form/concept this tenant does not contain to -1 (an id that
  -- never matches a form_id or an obs) BEFORE the variables are inlined into
  -- the dynamic INSERT below. A NULL inlined via CONCAT would make the whole
  -- statement NULL, so PREPARE would fail and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column (or, for
  -- a form, a family that contributes no visits). The "no source form at all"
  -- case keeps its own fail-fast guard above.
  SET f_nut            = IFNULL(f_nut, -1);
  SET f_cna            = IFNULL(f_cna, -1);
  SET f_imam           = IFNULL(f_imam, -1);
  SET f_epi            = IFNULL(f_epi, -1);
  SET f_iic            = IFNULL(f_iic, -1);
  SET c_weight         = IFNULL(c_weight, -1);
  SET c_height         = IFNULL(c_height, -1);
  SET c_length         = IFNULL(c_length, -1);
  SET c_muac_imam      = IFNULL(c_muac_imam, -1);
  SET c_muac_cna       = IFNULL(c_muac_cna, -1);
  SET c_nut_status     = IFNULL(c_nut_status, -1);
  SET c_imam_indicator = IFNULL(c_imam_indicator, -1);
  SET c_edema_grade    = IFNULL(c_edema_grade, -1);
  SET c_wfl_h          = IFNULL(c_wfl_h, -1);
  SET c_bf_6m          = IFNULL(c_bf_6m, -1);
  SET c_bf_light_food  = IFNULL(c_bf_light_food, -1);
  SET c_nut_counsel    = IFNULL(c_nut_counsel, -1);
  SET c_imam_admitted  = IFNULL(c_imam_admitted, -1);
  SET c_imam_discharge = IFNULL(c_imam_discharge, -1);
  SET c_nut_interven   = IFNULL(c_nut_interven, -1);
  SET c_mother_name    = IFNULL(c_mother_name, -1);
  SET a_yes            = IFNULL(a_yes, -1);
  SET a_normal         = IFNULL(a_normal, -1);
  SET a_moderate       = IFNULL(a_moderate, -1);
  SET a_severe         = IFNULL(a_severe, -1);
  SET a_mild           = IFNULL(a_mild, -1);
  SET a_imam_normal    = IFNULL(a_imam_normal, -1);
  SET a_imam_mam       = IFNULL(a_imam_mam, -1);
  SET a_imam_sam       = IFNULL(a_imam_sam, -1);
  SET a_imam_sc        = IFNULL(a_imam_sc, -1);
  SET a_imam_otp       = IFNULL(a_imam_otp, -1);
  SET a_imam_refer     = IFNULL(a_imam_refer, -1);

  -- Affected PATIENTS: because the row grain is one row per child, any change
  -- to any one of a child's encounters invalidates that child's whole row, so
  -- the unit of delete+rebuild is the PATIENT (not the encounter as in the
  -- encounter-grained registers). The LEFT JOIN to obs keeps an encounter that
  -- changed but has no obs yet.
  DROP TEMPORARY TABLE IF EXISTS _gmp_affected_pat;
  CREATE TEMPORARY TABLE _gmp_affected_pat (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _gmp_affected_pat (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  LEFT JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id IN (f_nut, f_cna, f_imam)
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_gmp_register r ',
                  'INNER JOIN _gmp_affected_pat a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- ------------------------------------------------------------------
  -- Per-VISIT staging. One row per (patient, encounter) carrying that
  -- visit's slot coordinates and its GMP / screening / TAAC payloads.
  -- Building this first keeps the wide per-child pivot below readable.
  -- ------------------------------------------------------------------
  DROP TEMPORARY TABLE IF EXISTS _gmp_visit;
  CREATE TEMPORARY TABLE _gmp_visit (
    patient_id   INT(11)      NOT NULL,
    encounter_id INT(11)      NOT NULL,
    visit_date   DATE         NOT NULL,
    ec_year      INT(11)      NOT NULL,
    ec_month     INT(11)      NOT NULL,
    age_months   INT(11)      DEFAULT NULL,
    gmp_payload  VARCHAR(80)  DEFAULT NULL,
    scr_payload  VARCHAR(160) DEFAULT NULL,
    taac_payload VARCHAR(120) DEFAULT NULL,
    action_code  VARCHAR(10)  DEFAULT NULL,
    PRIMARY KEY (encounter_id),
    INDEX (patient_id)
  ) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

  -- fn_gc_to_ec_date returns 'DD/MM/YYYY' in the Ethiopian calendar; the month
  -- and year components are parsed back out to index the grid slots. Pagume
  -- (EC month 13) is folded into month 12, since the paper grid has only
  -- twelve monthly cells per year band.
  SET @s = CONCAT('INSERT INTO _gmp_visit (
    patient_id, encounter_id, visit_date, ec_year, ec_month, age_months,
    gmp_payload, scr_payload, taac_payload, action_code
  )
  SELECT
    agg.patient_id,
    agg.encounter_id,
    agg.visit_date,
    CAST(SUBSTRING_INDEX(fn_gc_to_ec_date(agg.visit_date), ''/'', -1) AS UNSIGNED) AS ec_year,
    LEAST(CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(fn_gc_to_ec_date(agg.visit_date), ''/'', 2), ''/'', -1) AS UNSIGNED), 12) AS ec_month,
    agg.age_months,
    -- GMP payload: day|age|weight|weight-for-age code. Emitted only for
    -- children under 2 years, matching the printed "GMP for Under 2 Years"
    -- block. NULLIF keeps a slot with no GMP content genuinely empty.
    IF(agg.age_months < 24,
       NULLIF(CONCAT_WS(''|'',
         DAY(agg.visit_date),
         IFNULL(agg.age_months, ''''),
         IFNULL(agg.weight, ''''),
         IFNULL(agg.wfa_code, '''')), ''''),
       NULL)                                                          AS gmp_payload,
    -- Screening payload: day|age|weight|height|muac|oedema|class|hfa|dev
    NULLIF(CONCAT_WS(''|'',
      DAY(agg.visit_date),
      IFNULL(agg.age_months, ''''),
      IFNULL(agg.weight, ''''),
      IFNULL(agg.height_length, ''''),
      IFNULL(agg.muac, ''''),
      IFNULL(agg.oedema, ''''),
      IFNULL(agg.screening_class, ''''),
      IFNULL(agg.hfa_code, ''''),
      IFNULL(agg.dev_milestone, '''')), '''')                         AS scr_payload,
    -- TAAC payload: day|age|breastfeeding|initiationCF|complementaryFeeding|
    --               feedingSickChild|careChildDevelopment.
    -- Only emitted when at least one counselling tick is present, so a visit
    -- with no counselling leaves the TAAC cell blank rather than printing a
    -- bare date.
    IF(agg.bf IS NOT NULL OR agg.init_cf IS NOT NULL OR agg.comp_feeding IS NOT NULL
       OR agg.sick_child IS NOT NULL OR agg.child_dev IS NOT NULL,
       CONCAT_WS(''|'',
         DAY(agg.visit_date),
         IFNULL(agg.age_months, ''''),
         IFNULL(agg.bf, ''''),
         IFNULL(agg.init_cf, ''''),
         IFNULL(agg.comp_feeding, ''''),
         IFNULL(agg.sick_child, ''''),
         IFNULL(agg.child_dev, '''')),
       NULL)                                                          AS taac_payload,
    agg.action_code
  FROM (
    SELECT
      e2.encounter_id,
      e2.patient_id,
      fn_local_date(e2.encounter_datetime)                                     AS visit_date,
      TIMESTAMPDIFF(MONTH, p.birthdate, fn_local_date(e2.encounter_datetime))  AS age_months,
      -- Weight (kg) — the same concept 5089 on all three forms.
      MAX(CASE WHEN o.concept_id = ', c_weight, ' THEN o.value_numeric ELSE NULL END) AS weight,
      -- Height/Length (cm): IMAM records Length separately for under-2s; the
      -- register prints a single Height/Length cell, so Length wins when present.
      COALESCE(
        MAX(CASE WHEN o.concept_id = ', c_length, ' THEN o.value_numeric ELSE NULL END),
        MAX(CASE WHEN o.concept_id = ', c_height, ' THEN o.value_numeric ELSE NULL END)
      )                                                               AS height_length,
      -- MUAC (cm): IMAM uses 1343, the Child Nutritional Assessment form uses
      -- its own concept; both feed the one printed MUAC cell.
      COALESCE(
        MAX(CASE WHEN o.concept_id = ', c_muac_imam, ' THEN o.value_numeric ELSE NULL END),
        MAX(CASE WHEN o.concept_id = ', c_muac_cna,  ' THEN o.value_numeric ELSE NULL END)
      )                                                               AS muac,
      -- (10) Weight-for-age code N / MU / SU. The forms do not carry a WFA
      -- Z-score band, so the Nutrition form''s Nutritional Status
      -- (Normal/Moderate/Severe) is mapped onto the printed underweight codes.
      MAX(CASE WHEN e2.form_id = ', f_nut, ' AND o.concept_id = ', c_nut_status, ' THEN
        CASE o.value_coded
          WHEN ', a_normal,   ' THEN ''N''
          WHEN ', a_moderate, ' THEN ''MU''
          WHEN ', a_severe,   ' THEN ''SU''
          ELSE NULL END
      ELSE NULL END)                                                  AS wfa_code,
      -- (35) Bilateral oedema Y/N — from the CNA Edema Grade: any recorded
      -- grade is a positive finding, so it reads Y.
      MAX(CASE WHEN e2.form_id = ', f_cna, ' AND o.concept_id = ', c_edema_grade, '
                    AND o.value_coded IN (', a_mild, ',', a_moderate, ',', a_severe, ') THEN ''Y''
           ELSE NULL END)                                             AS oedema,
      -- (35) Screening classification N / MAM / SAM — from the IMAM Indicator.
      MAX(CASE WHEN e2.form_id = ', f_imam, ' AND o.concept_id = ', c_imam_indicator, ' THEN
        CASE o.value_coded
          WHEN ', a_imam_normal, ' THEN ''N''
          WHEN ', a_imam_mam,    ' THEN ''MAM''
          WHEN ', a_imam_sam,    ' THEN ''SAM''
          ELSE NULL END
      ELSE NULL END)                                                  AS screening_class,
      -- (35) Height/length-for-age code — the CNA Weight for Length/Height
      -- free-text field is the only stature classification captured.
      MAX(CASE WHEN e2.form_id = ', f_cna, ' AND o.concept_id = ', c_wfl_h, ' THEN o.value_text ELSE NULL END)
                                                                      AS hfa_code,
      -- (35) Developmental milestone classification (NDD/SDD/DD) — no source
      -- field on any nutrition form, so it is always NULL. Kept as an explicit
      -- payload position so the printed sub-row keeps its place in the cell.
      CAST(NULL AS CHAR)                                              AS dev_milestone,
      -- (60) TAAC: counselling on breastfeeding.
      MAX(CASE WHEN e2.form_id = ', f_nut, ' AND o.concept_id = ', c_bf_6m, ' AND o.value_coded = ', a_yes, ' THEN ''Y'' ELSE NULL END)
                                                                      AS bf,
      -- (60) TAAC: initiation of complementary feeding — the Nutrition form''s
      -- "Breast Feeding and Light Food" is the initiation-of-complementary-
      -- feeding signal.
      MAX(CASE WHEN e2.form_id = ', f_nut, ' AND o.concept_id = ', c_bf_light_food, ' AND o.value_coded = ', a_yes, ' THEN ''Y'' ELSE NULL END)
                                                                      AS init_cf,
      -- (60) TAAC: complementary feeding code (DD/FF/FC) — no source field, so
      -- always NULL; the payload position is kept for the printed sub-row.
      CAST(NULL AS CHAR)                                              AS comp_feeding,
      -- (60) TAAC: feeding of sick child — the CNA Nutritional Counseling
      -- free-text is the only counselling record; its presence is the tick.
      MAX(CASE WHEN e2.form_id = ', f_cna, ' AND o.concept_id = ', c_nut_counsel, '
                    AND o.value_text IS NOT NULL AND o.value_text <> '''' THEN ''Y''
           ELSE NULL END)                                             AS sick_child,
      -- (60) TAAC: care for child development — no source field, always NULL.
      CAST(NULL AS CHAR)                                              AS child_dev,
      -- (73) Action code 1..6: 1 Referral, 2 OTP, 3 SC, 4 TSFP, 5 PSNP,
      -- 6 Other. Only Referral / OTP / SC are derivable (from IMAM);
      -- TSFP and PSNP have no source field. A CNA Nutritional Intervention
      -- with no IMAM disposition reads as 6 (Other).
      MAX(CASE
        WHEN e2.form_id = ', f_imam, ' AND o.concept_id = ', c_imam_discharge, ' AND o.value_coded = ', a_imam_refer, ' THEN ''1''
        WHEN e2.form_id = ', f_imam, ' AND o.concept_id = ', c_imam_admitted,  ' AND o.value_coded = ', a_imam_otp,   ' THEN ''2''
        WHEN e2.form_id = ', f_imam, ' AND o.concept_id = ', c_imam_admitted,  ' AND o.value_coded = ', a_imam_sc,    ' THEN ''3''
        WHEN e2.form_id = ', f_cna,  ' AND o.concept_id = ', c_nut_interven, '
             AND o.value_text IS NOT NULL AND o.value_text <> '''' THEN ''6''
        ELSE NULL END)                                                AS action_code
    FROM encounter e2
    INNER JOIN person p ON p.person_id = e2.patient_id AND p.voided = 0
    LEFT JOIN obs o ON o.encounter_id = e2.encounter_id AND o.voided = 0
    WHERE e2.voided = 0
      AND e2.form_id IN (', f_nut, ',', f_cna, ',', f_imam, ')
      AND e2.patient_id IN (SELECT patient_id FROM _gmp_affected_pat)
      -- Age scope: under-five children only. Clients with no recorded
      -- birthdate are excluded, since their age cannot be established.
      AND p.birthdate IS NOT NULL
      AND TIMESTAMPDIFF(MONTH, p.birthdate, fn_local_date(e2.encounter_datetime)) BETWEEN 0 AND 59
    GROUP BY e2.encounter_id, e2.patient_id, e2.encounter_datetime, p.birthdate
  ) agg');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Anchor each child''s Year 1 band on the EC year of their FIRST qualifying
  -- visit, then keep only the two-year window the paper page covers.
  DROP TEMPORARY TABLE IF EXISTS _gmp_anchor;
  CREATE TEMPORARY TABLE _gmp_anchor (
    patient_id       INT(11) NOT NULL PRIMARY KEY,
    register_ec_year INT(11) NOT NULL,
    first_visit_date DATE    NOT NULL,
    last_visit_date  DATE    NOT NULL
  ) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

  INSERT INTO _gmp_anchor (patient_id, register_ec_year, first_visit_date, last_visit_date)
  SELECT v.patient_id,
         MIN(v.ec_year),
         MIN(v.visit_date),
         MAX(v.visit_date)
  FROM _gmp_visit v
  GROUP BY v.patient_id;

  -- year_band: 1 for the anchor EC year, 2 for the following one. Visits
  -- outside the window get NULL and are excluded from the pivot below.
  ALTER TABLE _gmp_visit ADD COLUMN year_band INT(11) DEFAULT NULL;
  UPDATE _gmp_visit v
  INNER JOIN _gmp_anchor a ON a.patient_id = v.patient_id
  SET v.year_band = CASE v.ec_year - a.register_ec_year
                      WHEN 0 THEN 1
                      WHEN 1 THEN 2
                      ELSE NULL END;

  -- ------------------------------------------------------------------
  -- Collapse the per-visit rows into ONE wide row per child, in a SINGLE
  -- pass over _gmp_visit.
  --
  -- This has to be one pass: MySQL cannot reference the same TEMPORARY table
  -- more than once in a statement ("Can't reopen table"), so a subquery per
  -- grid cell is not an option. Instead every slot is a conditional aggregate
  -- over the one scan. Within a slot the LATEST visit wins (matching how a
  -- paper cell is overwritten): the candidates are concatenated in visit order
  -- separated by 0x1D (ASCII group separator, which cannot occur in the
  -- payloads) and the last one is taken.
  -- ------------------------------------------------------------------
  DROP TEMPORARY TABLE IF EXISTS _gmp_slots;
  CREATE TEMPORARY TABLE _gmp_slots (
    patient_id   INT(11) NOT NULL PRIMARY KEY,
    gmp_y1_m1    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m2    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m3    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m4    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m5    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m6    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m7    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m8    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m9    VARCHAR(80) DEFAULT NULL,
    gmp_y1_m10   VARCHAR(80) DEFAULT NULL,
    gmp_y1_m11   VARCHAR(80) DEFAULT NULL,
    gmp_y1_m12   VARCHAR(80) DEFAULT NULL,
    gmp_y2_m1    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m2    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m3    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m4    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m5    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m6    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m7    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m8    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m9    VARCHAR(80) DEFAULT NULL,
    gmp_y2_m10   VARCHAR(80) DEFAULT NULL,
    gmp_y2_m11   VARCHAR(80) DEFAULT NULL,
    gmp_y2_m12   VARCHAR(80) DEFAULT NULL,
    scr_y1_m1    VARCHAR(160) DEFAULT NULL,
    scr_y1_m2    VARCHAR(160) DEFAULT NULL,
    scr_y1_m3    VARCHAR(160) DEFAULT NULL,
    scr_y1_m4    VARCHAR(160) DEFAULT NULL,
    scr_y1_m5    VARCHAR(160) DEFAULT NULL,
    scr_y1_m6    VARCHAR(160) DEFAULT NULL,
    scr_y1_m7    VARCHAR(160) DEFAULT NULL,
    scr_y1_m8    VARCHAR(160) DEFAULT NULL,
    scr_y1_m9    VARCHAR(160) DEFAULT NULL,
    scr_y1_m10   VARCHAR(160) DEFAULT NULL,
    scr_y1_m11   VARCHAR(160) DEFAULT NULL,
    scr_y1_m12   VARCHAR(160) DEFAULT NULL,
    scr_y2_m1    VARCHAR(160) DEFAULT NULL,
    scr_y2_m2    VARCHAR(160) DEFAULT NULL,
    scr_y2_m3    VARCHAR(160) DEFAULT NULL,
    scr_y2_m4    VARCHAR(160) DEFAULT NULL,
    scr_y2_m5    VARCHAR(160) DEFAULT NULL,
    scr_y2_m6    VARCHAR(160) DEFAULT NULL,
    scr_y2_m7    VARCHAR(160) DEFAULT NULL,
    scr_y2_m8    VARCHAR(160) DEFAULT NULL,
    scr_y2_m9    VARCHAR(160) DEFAULT NULL,
    scr_y2_m10   VARCHAR(160) DEFAULT NULL,
    scr_y2_m11   VARCHAR(160) DEFAULT NULL,
    scr_y2_m12   VARCHAR(160) DEFAULT NULL,
    taac_m1      VARCHAR(120) DEFAULT NULL,
    taac_m2      VARCHAR(120) DEFAULT NULL,
    taac_m3      VARCHAR(120) DEFAULT NULL,
    taac_m4      VARCHAR(120) DEFAULT NULL,
    taac_m5      VARCHAR(120) DEFAULT NULL,
    taac_m6      VARCHAR(120) DEFAULT NULL,
    taac_m7      VARCHAR(120) DEFAULT NULL,
    taac_m8      VARCHAR(120) DEFAULT NULL,
    taac_m9      VARCHAR(120) DEFAULT NULL,
    taac_m10     VARCHAR(120) DEFAULT NULL,
    taac_m11     VARCHAR(120) DEFAULT NULL,
    taac_m12     VARCHAR(120) DEFAULT NULL,
    action_code  VARCHAR(10) DEFAULT NULL
  ) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

  -- GROUP_CONCAT truncates at group_concat_max_len (1024 by default), which
  -- would silently corrupt a slot whose candidate list is long. Raise it for
  -- this session so the concatenated candidates always survive intact.
  SET SESSION group_concat_max_len = 1000000;

  INSERT INTO _gmp_slots
  SELECT
    v.patient_id,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 1 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m1,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 2 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m2,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 3 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m3,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 4 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m4,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 5 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m5,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 6 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m6,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 7 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m7,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 8 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m8,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 9 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m9,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 10 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m10,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 11 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m11,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 12 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y1_m12,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 1 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m1,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 2 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m2,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 3 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m3,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 4 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m4,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 5 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m5,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 6 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m6,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 7 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m7,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 8 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m8,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 9 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m9,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 10 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m10,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 11 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m11,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 12 AND v.gmp_payload IS NOT NULL THEN v.gmp_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS gmp_y2_m12,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 1 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m1,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 2 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m2,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 3 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m3,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 4 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m4,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 5 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m5,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 6 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m6,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 7 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m7,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 8 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m8,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 9 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m9,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 10 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m10,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 11 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m11,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 12 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y1_m12,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 1 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m1,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 2 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m2,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 3 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m3,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 4 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m4,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 5 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m5,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 6 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m6,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 7 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m7,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 8 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m8,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 9 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m9,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 10 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m10,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 11 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m11,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 2 AND v.ec_month = 12 AND v.scr_payload IS NOT NULL THEN v.scr_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS scr_y2_m12,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 1 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m1,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 2 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m2,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 3 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m3,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 4 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m4,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 5 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m5,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 6 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m6,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 7 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m7,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 8 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m8,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 9 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m9,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 10 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m10,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 11 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m11,
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.year_band = 1 AND v.ec_month = 12 AND v.taac_payload IS NOT NULL THEN v.taac_payload END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS taac_m12,
    -- (73) Action: the most recent recorded action across all the child's visits.
    SUBSTRING_INDEX(GROUP_CONCAT(
      CASE WHEN v.action_code IS NOT NULL THEN v.action_code END
      ORDER BY v.visit_date, v.encounter_id SEPARATOR 0x1D), 0x1D, -1)  AS action_code
  FROM _gmp_visit v
  GROUP BY v.patient_id;

  -- ------------------------------------------------------------------
  -- Per-child pivot into the wide register row. Each slot takes the LAST
  -- visit in that EC month (MAX over encounter_id) so a month with two
  -- visits shows the most recent, matching how a paper cell is overwritten.
  -- ------------------------------------------------------------------
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_gmp_register (
    patient_id, uuid, first_visit_date, last_visit_date, register_ec_year,
    mrn, child_name, dob, age_months, sex, mother_name,',
    -- slot column list
    'gmp_y1_m1,gmp_y1_m2,gmp_y1_m3,gmp_y1_m4,gmp_y1_m5,gmp_y1_m6,',
    'gmp_y1_m7,gmp_y1_m8,gmp_y1_m9,gmp_y1_m10,gmp_y1_m11,gmp_y1_m12,',
    'gmp_y2_m1,gmp_y2_m2,gmp_y2_m3,gmp_y2_m4,gmp_y2_m5,gmp_y2_m6,',
    'gmp_y2_m7,gmp_y2_m8,gmp_y2_m9,gmp_y2_m10,gmp_y2_m11,gmp_y2_m12,',
    'scr_y1_m1,scr_y1_m2,scr_y1_m3,scr_y1_m4,scr_y1_m5,scr_y1_m6,',
    'scr_y1_m7,scr_y1_m8,scr_y1_m9,scr_y1_m10,scr_y1_m11,scr_y1_m12,',
    'scr_y2_m1,scr_y2_m2,scr_y2_m3,scr_y2_m4,scr_y2_m5,scr_y2_m6,',
    'scr_y2_m7,scr_y2_m8,scr_y2_m9,scr_y2_m10,scr_y2_m11,scr_y2_m12,',
    'taac_m1,taac_m2,taac_m3,taac_m4,taac_m5,taac_m6,',
    'taac_m7,taac_m8,taac_m9,taac_m10,taac_m11,taac_m12,',
    'action_code, date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      a.patient_id,
      p.uuid,
      a.first_visit_date,
      a.last_visit_date,
      a.register_ec_year,
      (SELECT hid.identifier FROM patient_identifier hid
         WHERE hid.patient_id = a.patient_id AND hid.voided = 0
           AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
         ORDER BY hid.preferred DESC, hid.patient_identifier_id
         LIMIT 1)                                                     AS mrn,
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS child_name,
      p.birthdate                                                     AS dob,
      TIMESTAMPDIFF(MONTH, p.birthdate, a.last_visit_date)            AS age_months,
      CASE p.gender WHEN ''M'' THEN ''M'' WHEN ''F'' THEN ''F'' ELSE p.gender END AS sex,
      -- (6) Mother''s name: not on any nutrition form, so it is looked up from
      -- the child''s most recent EPI / Infant Immunization Card encounter.
      (SELECT mo.value_text
         FROM obs mo
         INNER JOIN encounter me ON me.encounter_id = mo.encounter_id AND me.voided = 0
         WHERE mo.person_id = a.patient_id AND mo.voided = 0
           AND mo.concept_id = ', c_mother_name, '
           AND me.form_id IN (', f_epi, ',', f_iic, ')
           AND mo.value_text IS NOT NULL AND mo.value_text <> ''''
         ORDER BY me.encounter_datetime DESC, mo.obs_id DESC
         LIMIT 1)                                                     AS mother_name,',
    -- Grid cells + action, already collapsed per child by _gmp_slots above.
    '
      s.gmp_y1_m1,
      s.gmp_y1_m2,
      s.gmp_y1_m3,
      s.gmp_y1_m4,
      s.gmp_y1_m5,
      s.gmp_y1_m6,
      s.gmp_y1_m7,
      s.gmp_y1_m8,
      s.gmp_y1_m9,
      s.gmp_y1_m10,
      s.gmp_y1_m11,
      s.gmp_y1_m12,
      s.gmp_y2_m1,
      s.gmp_y2_m2,
      s.gmp_y2_m3,
      s.gmp_y2_m4,
      s.gmp_y2_m5,
      s.gmp_y2_m6,
      s.gmp_y2_m7,
      s.gmp_y2_m8,
      s.gmp_y2_m9,
      s.gmp_y2_m10,
      s.gmp_y2_m11,
      s.gmp_y2_m12,
      s.scr_y1_m1,
      s.scr_y1_m2,
      s.scr_y1_m3,
      s.scr_y1_m4,
      s.scr_y1_m5,
      s.scr_y1_m6,
      s.scr_y1_m7,
      s.scr_y1_m8,
      s.scr_y1_m9,
      s.scr_y1_m10,
      s.scr_y1_m11,
      s.scr_y1_m12,
      s.scr_y2_m1,
      s.scr_y2_m2,
      s.scr_y2_m3,
      s.scr_y2_m4,
      s.scr_y2_m5,
      s.scr_y2_m6,
      s.scr_y2_m7,
      s.scr_y2_m8,
      s.scr_y2_m9,
      s.scr_y2_m10,
      s.scr_y2_m11,
      s.scr_y2_m12,
      s.taac_m1,
      s.taac_m2,
      s.taac_m3,
      s.taac_m4,
      s.taac_m5,
      s.taac_m6,
      s.taac_m7,
      s.taac_m8,
      s.taac_m9,
      s.taac_m10,
      s.taac_m11,
      s.taac_m12,
      s.action_code,
      (SELECT MIN(e3.date_created) FROM encounter e3
         WHERE e3.patient_id = a.patient_id
           AND e3.form_id IN (', f_nut, ',', f_cna, ',', f_imam, ')
           AND e3.voided = 0)                                         AS date_created,
      (SELECT MAX(IF(e4.date_changed IS NULL OR e4.date_changed = ''0000-00-00 00:00:00'', NULL, e4.date_changed))
         FROM encounter e4
         WHERE e4.patient_id = a.patient_id
           AND e4.form_id IN (', f_nut, ',', f_cna, ',', f_imam, ')
           AND e4.voided = 0)                                         AS date_last_modified,
      0 AS voided
    FROM _gmp_anchor a
    INNER JOIN _gmp_slots s  ON s.patient_id = a.patient_id
    INNER JOIN person p      ON p.person_id = a.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = a.patient_id AND pn.voided = 0 AND pn.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    uuid               = new_row.uuid,
    first_visit_date   = new_row.first_visit_date,
    last_visit_date    = new_row.last_visit_date,
    register_ec_year   = new_row.register_ec_year,
    mrn                = new_row.mrn,
    child_name         = new_row.child_name,
    dob                = new_row.dob,
    age_months         = new_row.age_months,
    sex                = new_row.sex,
    mother_name        = new_row.mother_name,
    action_code        = new_row.action_code,
    date_created       = new_row.date_created,
    date_last_modified = new_row.date_last_modified,
    voided             = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _gmp_visit;
  DROP TEMPORARY TABLE IF EXISTS _gmp_slots;
  DROP TEMPORARY TABLE IF EXISTS _gmp_anchor;
  DROP TEMPORARY TABLE IF EXISTS _gmp_affected_pat;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_gmp_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed GMP register", CONCAT("Time: ", NOW());
END
