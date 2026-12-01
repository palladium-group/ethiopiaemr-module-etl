CREATE PROCEDURE sp_populate_etl_ayh_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Integrated Adolescent and Youth Health (AYH) Service Register.
  --
  -- There is NO dedicated AYH form in the content package (report gap analysis,
  -- section 8), so the register is assembled ACROSS three source form families:
  --   * FP  "Family Planning Register"    70577a57-5ec5-48b5-b15c-8d580fd6181d
  --   * CAC "Comprehensive Abortion Care" 68bd7f46-177c-44b3-a6fa-0ef05b32d89b
  --   * SAC "Safe Abortion"               1e55759a-04ca-4c6f-9d26-d7fbf1497e34
  --
  -- ROW GRAIN: one row per QUALIFYING ENCOUNTER. Each encounter yields exactly
  -- one row dated by that encounter; the columns belonging to the OTHER form
  -- family stay NULL on that row. There is deliberately no cross-encounter
  -- blending, so every row is truthful to one real visit (a client seen on both
  -- an FP and a CAC form the same day correctly appears as two register lines).
  -- source_form records the originating family ('FP' / 'CAC' / 'SAC').
  --
  -- AGE SCOPE: only clients aged 10-29 (inclusive) at the encounter date are
  -- included, matching the safe/post-abortion tally bands printed on the
  -- register (10-14, 15-19, 20-24, 25-29).
  --
  -- The same semantic concept has DIFFERENT uuids on the FP and CAC forms
  -- (target population, oral contraceptive, implant, HIV result). Both sets are
  -- resolved and mapped onto the SAME register codes so a column reads
  -- identically regardless of which form produced the row.
  --
  -- Paper columns with no source field anywhere in the package are not modeled
  -- here and are emitted as constant NULL by the report SQL: col 5
  -- (Woreda/Kebele), 6 (Gott/Ketena), 9 (comprehensive AYH counseling),
  -- 10 (referred from), 12 (HIV re-testing accepted), 19 (HCG pregnancy test),
  -- 22 (STI syndromic), 23 (substance abuse), 24 (psychotic problem),
  -- 25 (SGBV survivor), 26 (NCD screening), 27 (menstrual hygiene) and
  -- 28 (refer/link to other service).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  -- source forms
  DECLARE f_fp             INT;  -- Family Planning Register     70577a57-…
  DECLARE f_cac            INT;  -- Comprehensive Abortion Care  68bd7f46-…
  DECLARE f_sac            INT;  -- Safe Abortion                1e55759a-…
  -- shared / demographic concepts
  DECLARE c_marital        INT;  -- Marital Status (FP)          1054
  -- FP form concepts
  DECLARE c_fp_hiv_perf    INT;  -- Hiv Test Performed (FP)      164401
  DECLARE c_fp_hiv_result  INT;  -- Hiv Result (FP)              1396
  DECLARE c_fp_hiv_linked  INT;  -- Hiv Positive Linked ART (FP) 164849
  DECLARE c_fp_target_pop  INT;  -- Target Population Cat (FP)   4f8a2b1c-…
  DECLARE c_fp_user_type   INT;  -- User Type (FP)               1e6f7081-…
  DECLARE c_fp_contra      INT;  -- Contraceptive Provided (FP)  374
  DECLARE c_fp_remark      INT;  -- Remark (FP)                  160632
  -- CAC form concepts
  DECLARE c_cac_hiv_acc    INT;  -- HIV test Accepted (CAC)      238bf262-…
  DECLARE c_cac_hiv_result INT;  -- HIV test Result (CAC)        f1871e41-…
  DECLARE c_cac_hiv_linked INT;  -- HIV positive linked ART(CAC) cb5b81ab-…
  DECLARE c_cac_target_pop INT;  -- Target Population (CAC)      b4222c91-…
  DECLARE c_cac_new_acc    INT;  -- New acceptor (CAC)           2be23aea-…
  DECLARE c_cac_rep_acc    INT;  -- Repeat acceptor (CAC)        5ccacd55-…
  DECLARE c_cac_contra     INT;  -- Contraceptive provided (CAC) d104e207-…
  DECLARE c_cac_safe_ab    INT;  -- Safe abortion care (CAC)     9fa62b0c-…
  DECLARE c_cac_pac_group  INT;  -- Post Abortion Care group     af4d2235-…
  DECLARE c_cac_remark     INT;  -- Remark (CAC)                 160632
  -- SAC form concepts
  DECLARE c_sac_contra     INT;  -- Accepted FP methods (SAC)    374
  DECLARE c_sac_remark     INT;  -- Remarks (SAC)                161011
  -- generic answers
  DECLARE a_yes            INT;  -- Yes                          1065
  DECLARE a_pos            INT;  -- Positive                     703
  DECLARE a_neg            INT;  -- Negative                     664
  DECLARE a_reactive       INT;  -- Reactive (CAC)               1228
  DECLARE a_nonreactive    INT;  -- Non-Reactive (CAC)           1229
  -- marital status answers
  DECLARE a_single         INT;  -- Single                       1057
  DECLARE a_married        INT;  -- Married                      5555
  DECLARE a_divorced       INT;  -- Divorced                     1058
  DECLARE a_widowed        INT;  -- Widowed                      1059
  -- FP user-type answers
  DECLARE a_new            INT;  -- User Type: New               763a1d59-…
  DECLARE a_existing       INT;  -- User Type: Existing          6bee05c0-…
  -- target population answers (FP set)
  DECLARE a_fcsw           INT;  -- Female Commercial Sex Workers 160579
  DECLARE a_ldd            INT;  -- Long Distance Drivers         162198
  DECLARE a_mobile         INT;  -- Mobile/Daily Laborers (FP)    7e9f1a2b-…
  DECLARE a_prisoner       INT;  -- Prisoners                     162277
  DECLARE a_ovc            INT;  -- OVC (FP)                      1174
  DECLARE a_child_plhiv    INT;  -- Children of PLHIV (FP)        1393
  DECLARE a_partner_plhiv  INT;  -- Partner of PLHIV (FP)         8f0a2b3c-…
  DECLARE a_other_marps    INT;  -- Other Marps (FP)              9a1b3c4d-…
  DECLARE a_general        INT;  -- General Population (FP)       0b2c4d5e-…
  -- target population answers (CAC set — different uuids, same semantics)
  DECLARE a_mobile2        INT;  -- Mobile workers/daily lab (CAC) 9ace0312-…
  DECLARE a_ovc2           INT;  -- OVC (CAC)                      3248528a-…
  DECLARE a_child_plhiv2   INT;  -- Children of PLHIV (CAC)        6e9e044e-…
  DECLARE a_partner_plhiv2 INT;  -- Partner of PLHIV (CAC)         a1c83cfe-…
  DECLARE a_general2       INT;  -- General Population (CAC)       164928
  DECLARE a_other          INT;  -- Other                          5622
  -- contraceptive answers (union of the FP and CAC sets)
  DECLARE a_mac            INT;  -- Male Condom                   164813
  DECLARE a_fec            INT;  -- Female Condom                 164814
  DECLARE a_oc             INT;  -- Oral Contraceptive (FP)       5274
  DECLARE a_oc2            INT;  -- OC-Oral Contraceptive (CAC)   159783
  DECLARE a_ec             INT;  -- Emergency Contraception       160570
  DECLARE a_inj            INT;  -- Injectable                    5279
  DECLARE a_implanon       INT;  -- Implanon (FP)                 76022
  DECLARE a_implanon2      INT;  -- Imp-Implanon (CAC)            159589
  DECLARE a_iucd           INT;  -- IUCD                          5275
  DECLARE a_diaph          INT;  -- Diaphragm                     5278
  DECLARE a_sino           INT;  -- Sinoplant                     1359
  DECLARE a_jadelle        INT;  -- Jadelle                       1873

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing AYH register", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_fp  FROM form WHERE uuid = '70577a57-5ec5-48b5-b15c-8d580fd6181d' LIMIT 1;
  SELECT form_id INTO f_cac FROM form WHERE uuid = '68bd7f46-177c-44b3-a6fa-0ef05b32d89b' LIMIT 1;
  SELECT form_id INTO f_sac FROM form WHERE uuid = '1e55759a-04ca-4c6f-9d26-d7fbf1497e34' LIMIT 1;

  -- Guard: the register has no dedicated form of its own, so it is scoped to
  -- these three source forms. If NONE of them is installed the register cannot
  -- be built at all; the run is skipped and logged.
  -- Individual missing forms are tolerated (that family simply contributes no
  -- rows), since a tenant may deploy only a subset.
  IF f_fp IS NULL AND f_cac IS NULL AND f_sac IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_ayh_register', 'skipped', 'none of the AYH source forms (Family Planning Register 70577a57-…, Comprehensive Abortion Care 68bd7f46-…, Safe Abortion 1e55759a-…) found in form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_marital        FROM concept WHERE uuid = '1054AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_fp_hiv_perf    FROM concept WHERE uuid = '164401AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_fp_hiv_result  FROM concept WHERE uuid = '1396AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_fp_hiv_linked  FROM concept WHERE uuid = '164849AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_fp_target_pop  FROM concept WHERE uuid = '4f8a2b1c-3d5e-4567-8901-234567890abc' LIMIT 1;
  SELECT concept_id INTO c_fp_user_type   FROM concept WHERE uuid = '1e6f7081-9203-1234-ef01-56789012345a' LIMIT 1;
  SELECT concept_id INTO c_fp_contra      FROM concept WHERE uuid = '374AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_fp_remark      FROM concept WHERE uuid = '160632AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_cac_hiv_acc    FROM concept WHERE uuid = '238bf262-1226-4d31-81ac-e81142a98d9f' LIMIT 1;
  SELECT concept_id INTO c_cac_hiv_result FROM concept WHERE uuid = 'f1871e41-8238-4c06-9944-b367ac2aea42' LIMIT 1;
  SELECT concept_id INTO c_cac_hiv_linked FROM concept WHERE uuid = 'cb5b81ab-bf37-4e9f-9945-7ca5664edb6c' LIMIT 1;
  SELECT concept_id INTO c_cac_target_pop FROM concept WHERE uuid = 'b4222c91-c99a-420b-bfe6-b0719cd93c0a' LIMIT 1;
  SELECT concept_id INTO c_cac_new_acc    FROM concept WHERE uuid = '2be23aea-1f11-4db2-ae34-076ef078c5ff' LIMIT 1;
  SELECT concept_id INTO c_cac_rep_acc    FROM concept WHERE uuid = '5ccacd55-66c4-4e69-949b-4944421780e1' LIMIT 1;
  SELECT concept_id INTO c_cac_contra     FROM concept WHERE uuid = 'd104e207-545e-4895-8130-f00d361fb3e8' LIMIT 1;
  SELECT concept_id INTO c_cac_safe_ab    FROM concept WHERE uuid = '9fa62b0c-9677-482e-9228-521e30e51484' LIMIT 1;
  SELECT concept_id INTO c_cac_pac_group  FROM concept WHERE uuid = 'af4d2235-c719-4093-b416-b9d56d7de97b' LIMIT 1;
  SELECT concept_id INTO c_cac_remark     FROM concept WHERE uuid = '160632AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_sac_contra     FROM concept WHERE uuid = '374AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_sac_remark     FROM concept WHERE uuid = '161011AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  SELECT concept_id INTO a_yes            FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_pos            FROM concept WHERE uuid = '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_neg            FROM concept WHERE uuid = '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_reactive       FROM concept WHERE uuid = '1228AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_nonreactive    FROM concept WHERE uuid = '1229AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_single         FROM concept WHERE uuid = '1057AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_married        FROM concept WHERE uuid = '5555AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_divorced       FROM concept WHERE uuid = '1058AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_widowed        FROM concept WHERE uuid = '1059AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_new            FROM concept WHERE uuid = '763a1d59-f3b5-492a-ba63-f0a1562ce441' LIMIT 1;
  SELECT concept_id INTO a_existing       FROM concept WHERE uuid = '6bee05c0-d9e0-4c5f-9a8a-3cbad70fdc9d' LIMIT 1;
  SELECT concept_id INTO a_fcsw           FROM concept WHERE uuid = '160579AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ldd            FROM concept WHERE uuid = '162198AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_mobile         FROM concept WHERE uuid = '7e9f1a2b-4c6d-5678-9012-345678901de0' LIMIT 1;
  SELECT concept_id INTO a_prisoner       FROM concept WHERE uuid = '162277AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ovc            FROM concept WHERE uuid = '1174AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_child_plhiv    FROM concept WHERE uuid = '1393AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_partner_plhiv  FROM concept WHERE uuid = '8f0a2b3c-5d7e-6789-0123-456789012e0a' LIMIT 1;
  SELECT concept_id INTO a_other_marps    FROM concept WHERE uuid = '9a1b3c4d-6e8f-7890-1234-567890123f0a' LIMIT 1;
  SELECT concept_id INTO a_general        FROM concept WHERE uuid = '0b2c4d5e-7f9a-8901-2345-678901234a0b' LIMIT 1;
  SELECT concept_id INTO a_mobile2        FROM concept WHERE uuid = '9ace0312-2200-40c3-ac68-93f48c132988' LIMIT 1;
  SELECT concept_id INTO a_ovc2           FROM concept WHERE uuid = '3248528a-079b-46a3-85f8-0d28183727cb' LIMIT 1;
  SELECT concept_id INTO a_child_plhiv2   FROM concept WHERE uuid = '6e9e044e-e55e-44f5-8c4e-28a264cb9b77' LIMIT 1;
  SELECT concept_id INTO a_partner_plhiv2 FROM concept WHERE uuid = 'a1c83cfe-bc4d-4b81-b7b1-a594d43aa4c1' LIMIT 1;
  SELECT concept_id INTO a_general2       FROM concept WHERE uuid = '164928AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_other          FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_mac            FROM concept WHERE uuid = '164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_fec            FROM concept WHERE uuid = '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_oc             FROM concept WHERE uuid = '5274AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_oc2            FROM concept WHERE uuid = '159783AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ec             FROM concept WHERE uuid = '160570AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_inj            FROM concept WHERE uuid = '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implanon       FROM concept WHERE uuid = '76022AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implanon2      FROM concept WHERE uuid = '159589AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_iucd           FROM concept WHERE uuid = '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_diaph          FROM concept WHERE uuid = '5278AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_sino           FROM concept WHERE uuid = '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_jadelle        FROM concept WHERE uuid = '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Default any form/concept this tenant does not contain to -1 (an id that
  -- never matches a form_id or an obs) BEFORE the variables are inlined into
  -- the dynamic INSERT below. A NULL inlined via CONCAT would make the whole
  -- statement NULL, so PREPARE would fail and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column (or, for
  -- a form, a family that contributes no rows). The "no source form at all"
  -- case keeps its own fail-fast guard above.
  SET f_fp             = IFNULL(f_fp, -1);
  SET f_cac            = IFNULL(f_cac, -1);
  SET f_sac            = IFNULL(f_sac, -1);
  SET c_marital        = IFNULL(c_marital, -1);
  SET c_fp_hiv_perf    = IFNULL(c_fp_hiv_perf, -1);
  SET c_fp_hiv_result  = IFNULL(c_fp_hiv_result, -1);
  SET c_fp_hiv_linked  = IFNULL(c_fp_hiv_linked, -1);
  SET c_fp_target_pop  = IFNULL(c_fp_target_pop, -1);
  SET c_fp_user_type   = IFNULL(c_fp_user_type, -1);
  SET c_fp_contra      = IFNULL(c_fp_contra, -1);
  SET c_fp_remark      = IFNULL(c_fp_remark, -1);
  SET c_cac_hiv_acc    = IFNULL(c_cac_hiv_acc, -1);
  SET c_cac_hiv_result = IFNULL(c_cac_hiv_result, -1);
  SET c_cac_hiv_linked = IFNULL(c_cac_hiv_linked, -1);
  SET c_cac_target_pop = IFNULL(c_cac_target_pop, -1);
  SET c_cac_new_acc    = IFNULL(c_cac_new_acc, -1);
  SET c_cac_rep_acc    = IFNULL(c_cac_rep_acc, -1);
  SET c_cac_contra     = IFNULL(c_cac_contra, -1);
  SET c_cac_safe_ab    = IFNULL(c_cac_safe_ab, -1);
  SET c_cac_pac_group  = IFNULL(c_cac_pac_group, -1);
  SET c_cac_remark     = IFNULL(c_cac_remark, -1);
  SET c_sac_contra     = IFNULL(c_sac_contra, -1);
  SET c_sac_remark     = IFNULL(c_sac_remark, -1);
  SET a_yes            = IFNULL(a_yes, -1);
  SET a_pos            = IFNULL(a_pos, -1);
  SET a_neg            = IFNULL(a_neg, -1);
  SET a_reactive       = IFNULL(a_reactive, -1);
  SET a_nonreactive    = IFNULL(a_nonreactive, -1);
  SET a_single         = IFNULL(a_single, -1);
  SET a_married        = IFNULL(a_married, -1);
  SET a_divorced       = IFNULL(a_divorced, -1);
  SET a_widowed        = IFNULL(a_widowed, -1);
  SET a_new            = IFNULL(a_new, -1);
  SET a_existing       = IFNULL(a_existing, -1);
  SET a_fcsw           = IFNULL(a_fcsw, -1);
  SET a_ldd            = IFNULL(a_ldd, -1);
  SET a_mobile         = IFNULL(a_mobile, -1);
  SET a_prisoner       = IFNULL(a_prisoner, -1);
  SET a_ovc            = IFNULL(a_ovc, -1);
  SET a_child_plhiv    = IFNULL(a_child_plhiv, -1);
  SET a_partner_plhiv  = IFNULL(a_partner_plhiv, -1);
  SET a_other_marps    = IFNULL(a_other_marps, -1);
  SET a_general        = IFNULL(a_general, -1);
  SET a_mobile2        = IFNULL(a_mobile2, -1);
  SET a_ovc2           = IFNULL(a_ovc2, -1);
  SET a_child_plhiv2   = IFNULL(a_child_plhiv2, -1);
  SET a_partner_plhiv2 = IFNULL(a_partner_plhiv2, -1);
  SET a_general2       = IFNULL(a_general2, -1);
  SET a_other          = IFNULL(a_other, -1);
  SET a_mac            = IFNULL(a_mac, -1);
  SET a_fec            = IFNULL(a_fec, -1);
  SET a_oc             = IFNULL(a_oc, -1);
  SET a_oc2            = IFNULL(a_oc2, -1);
  SET a_ec             = IFNULL(a_ec, -1);
  SET a_inj            = IFNULL(a_inj, -1);
  SET a_implanon       = IFNULL(a_implanon, -1);
  SET a_implanon2      = IFNULL(a_implanon2, -1);
  SET a_iucd           = IFNULL(a_iucd, -1);
  SET a_diaph          = IFNULL(a_diaph, -1);
  SET a_sino           = IFNULL(a_sino, -1);
  SET a_jadelle        = IFNULL(a_jadelle, -1);

  -- Affected encounters: any encounter on one of the three source forms whose
  -- encounter or obs changed since last_sync. We delete + rebuild per affected
  -- ENCOUNTER, so editing an obs recomputes the whole row. The LEFT JOIN to obs
  -- keeps an encounter that changed but has no obs yet.
  DROP TEMPORARY TABLE IF EXISTS _ayh_affected_enc;
  CREATE TEMPORARY TABLE _ayh_affected_enc (encounter_id INT(11) PRIMARY KEY);

  INSERT INTO _ayh_affected_enc (encounter_id)
  SELECT DISTINCT e.encounter_id
  FROM encounter e
  LEFT JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id IN (f_fp, f_cac, f_sac)
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_ayh_register r ',
                  'INNER JOIN _ayh_affected_enc a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-encounter rebuild. The INSERT is wrapped in dynamic SQL only to
  -- template the ETL target schema; form/concept ids are inlined via CONCAT.
  -- Literal single quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY
  -- UPDATE uses a derived-table alias (new_row) instead of the deprecated
  -- VALUES().
  --
  -- The pivot aggregates obs per encounter with MAX(CASE ...). Columns that
  -- only exist on one form family are guarded by the form_id so a concept
  -- shared between forms (e.g. Remark 160632, Contraceptive 374) cannot bleed
  -- across families.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_ayh_register (
    encounter_id, patient_id, uuid, visit_date, source_form,
    mrn, client_name, dob, sex, age, marital_status,
    hiv_test_accepted, hiv_test_status, known_hiv_pos_art, target_pop_cat,
    new_acceptor, repeat_acceptor, contraceptive_code,
    safe_abortion_care, post_abortion_care,
    provider_name, remark,
    date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      agg.encounter_id,
      agg.patient_id,
      e.uuid,
      fn_local_date(e.encounter_datetime)                                       AS visit_date,
      CASE e.form_id
        WHEN ', f_fp,  ' THEN ''FP''
        WHEN ', f_cac, ' THEN ''CAC''
        WHEN ', f_sac, ' THEN ''SAC''
        ELSE NULL END                                                  AS source_form,
      (SELECT hid.identifier FROM patient_identifier hid
         WHERE hid.patient_id = agg.patient_id AND hid.voided = 0
           AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
         ORDER BY hid.preferred DESC, hid.patient_identifier_id
         LIMIT 1)                                                      AS mrn,
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS client_name,
      p.birthdate                                                      AS dob,
      CASE p.gender WHEN ''M'' THEN ''M'' WHEN ''F'' THEN ''F'' ELSE p.gender END AS sex,
      TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(e.encounter_datetime))     AS age,
      agg.marital_status,
      agg.hiv_test_accepted,
      agg.hiv_test_status,
      agg.known_hiv_pos_art,
      agg.target_pop_cat,
      agg.new_acceptor,
      agg.repeat_acceptor,
      agg.contraceptive_code,
      agg.safe_abortion_care,
      agg.post_abortion_care,
      (SELECT TRIM(CONCAT_WS('' '', prov_pn.given_name, prov_pn.family_name))
         FROM encounter_provider ep
         INNER JOIN provider prov ON prov.provider_id = ep.provider_id
         LEFT JOIN person_name prov_pn ON prov_pn.person_id = prov.person_id AND prov_pn.voided = 0 AND prov_pn.preferred = 1
         WHERE ep.encounter_id = agg.encounter_id AND ep.voided = 0
         ORDER BY ep.encounter_provider_id
         LIMIT 1)                                                      AS provider_name,
      agg.remark,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e2.encounter_id,
        e2.patient_id,
        -- (7) Marital status -> M / S / D / W  (FP form only)
        MAX(CASE WHEN e2.form_id = ', f_fp, ' AND o.concept_id = ', c_marital, ' THEN
          CASE o.value_coded
            WHEN ', a_married,  ' THEN ''M''
            WHEN ', a_single,   ' THEN ''S''
            WHEN ', a_divorced, ' THEN ''D''
            WHEN ', a_widowed,  ' THEN ''W''
            ELSE NULL END
        ELSE NULL END)                                                 AS marital_status,
        -- (11) HIV testing accepted: FP "Hiv Test Performed" / CAC "HIV test Accepted"
        MAX(CASE
          WHEN e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_hiv_perf, ' AND o.value_coded = ', a_yes, ' THEN ''Y''
          WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_hiv_acc, ' AND o.value_coded = ', a_yes, ' THEN ''Y''
          ELSE NULL END)                                               AS hiv_test_accepted,
        -- (13) HIV test status -> P / N. FP uses Positive/Negative, CAC uses
        -- Reactive/Non-Reactive; both map onto the register''s P/N.
        MAX(CASE
          WHEN e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_hiv_result, ' THEN
            CASE o.value_coded WHEN ', a_pos, ' THEN ''P'' WHEN ', a_neg, ' THEN ''N'' ELSE NULL END
          WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_hiv_result, ' THEN
            CASE o.value_coded WHEN ', a_reactive, ' THEN ''P'' WHEN ', a_nonreactive, ' THEN ''N'' ELSE NULL END
          ELSE NULL END)                                               AS hiv_test_status,
        -- (14) Known HIV positive linked from ART
        MAX(CASE
          WHEN e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_hiv_linked,  ' AND o.value_coded = ', a_yes, ' THEN ''Y''
          WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_hiv_linked, ' AND o.value_coded = ', a_yes, ' THEN ''Y''
          ELSE NULL END)                                               AS known_hiv_pos_art,
        -- (15) Targeted population category -> single letter code A..I.
        -- The FP and CAC forms use different answer uuids for the same
        -- categories; both sets map onto the same register letters.
        MAX(CASE WHEN (e2.form_id = ', f_fp, ' AND o.concept_id = ', c_fp_target_pop, ')
                   OR (e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_target_pop, ') THEN
          CASE o.value_coded
            WHEN ', a_fcsw,           ' THEN ''A''
            WHEN ', a_ldd,            ' THEN ''B''
            WHEN ', a_mobile,         ' THEN ''C''
            WHEN ', a_mobile2,        ' THEN ''C''
            WHEN ', a_prisoner,       ' THEN ''D''
            WHEN ', a_ovc,            ' THEN ''E''
            WHEN ', a_ovc2,           ' THEN ''E''
            WHEN ', a_child_plhiv,    ' THEN ''F''
            WHEN ', a_child_plhiv2,   ' THEN ''F''
            WHEN ', a_partner_plhiv,  ' THEN ''G''
            WHEN ', a_partner_plhiv2, ' THEN ''G''
            WHEN ', a_other_marps,    ' THEN ''H''
            WHEN ', a_other,          ' THEN ''H''
            WHEN ', a_general,        ' THEN ''I''
            WHEN ', a_general2,       ' THEN ''I''
            ELSE NULL END
        ELSE NULL END)                                                 AS target_pop_cat,
        -- (16) New acceptor: FP User Type = New, or CAC "New acceptor" = Yes
        MAX(CASE
          WHEN e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_user_type, ' AND o.value_coded = ', a_new, ' THEN ''Y''
          WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_new_acc,  ' AND o.value_coded = ', a_yes, ' THEN ''Y''
          ELSE NULL END)                                               AS new_acceptor,
        -- (17) Repeat acceptor: FP User Type = Existing, or CAC "Repeat acceptor" = Yes
        MAX(CASE
          WHEN e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_user_type, ' AND o.value_coded = ', a_existing, ' THEN ''Y''
          WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_rep_acc,  ' AND o.value_coded = ', a_yes,      ' THEN ''Y''
          ELSE NULL END)                                               AS repeat_acceptor,
        -- (18) Contraceptive method -> register abbreviation. Sourced from the
        -- FP "Contraceptive Provided", the CAC "Contraceptive provided"
        -- (checkbox: multiple obs possible) and the SAC "Accepted Family
        -- Planning methods". Multi-select values are joined with ''/''.
        NULLIF(GROUP_CONCAT(DISTINCT
          CASE WHEN (e2.form_id = ', f_fp,  ' AND o.concept_id = ', c_fp_contra,  ')
                 OR (e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_contra, ')
                 OR (e2.form_id = ', f_sac, ' AND o.concept_id = ', c_sac_contra, ') THEN
            CASE o.value_coded
              WHEN ', a_mac,       ' THEN ''MaC''
              WHEN ', a_fec,       ' THEN ''FeC''
              WHEN ', a_oc,        ' THEN ''OC''
              WHEN ', a_oc2,       ' THEN ''OC''
              WHEN ', a_ec,        ' THEN ''EC''
              WHEN ', a_inj,       ' THEN ''Inj''
              WHEN ', a_implanon,  ' THEN ''Imp''
              WHEN ', a_implanon2, ' THEN ''Imp''
              WHEN ', a_sino,      ' THEN ''Imp''
              WHEN ', a_jadelle,   ' THEN ''Imp''
              WHEN ', a_iucd,      ' THEN ''IUCD''
              WHEN ', a_diaph,     ' THEN ''Diaph''
              ELSE NULL END
          ELSE NULL END
          ORDER BY 1 SEPARATOR ''/''), '''')                           AS contraceptive_code,
        -- (20) Safe abortion care (CAC "Safe abortion care" = Yes)
        MAX(CASE WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_safe_ab, ' AND o.value_coded = ', a_yes, ' THEN ''Y'' ELSE NULL END)
                                                                       AS safe_abortion_care,
        -- (21) Post abortion care: the CAC form records PAC as an obsGroup, so
        -- the presence of a non-voided group obs is the tick.
        MAX(CASE WHEN e2.form_id = ', f_cac, ' AND o.concept_id = ', c_cac_pac_group, ' THEN ''Y'' ELSE NULL END)
                                                                       AS post_abortion_care,
        -- (30) Remark: FP/CAC use Remark 160632, SAC uses Remarks 161011.
        MAX(CASE
          WHEN e2.form_id IN (', f_fp, ',', f_cac, ') AND o.concept_id = ', c_fp_remark,  ' THEN o.value_text
          WHEN e2.form_id = ', f_sac, ' AND o.concept_id = ', c_sac_remark, ' THEN o.value_text
          ELSE NULL END)                                               AS remark
      FROM encounter e2
      LEFT JOIN obs o ON o.encounter_id = e2.encounter_id AND o.voided = 0
      WHERE e2.voided = 0
        AND e2.form_id IN (', f_fp, ',', f_cac, ',', f_sac, ')
        AND e2.encounter_id IN (SELECT encounter_id FROM _ayh_affected_enc)
      GROUP BY e2.encounter_id, e2.patient_id
    ) agg
    INNER JOIN encounter e   ON e.encounter_id = agg.encounter_id
    INNER JOIN person p      ON p.person_id = agg.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = agg.patient_id AND pn.voided = 0 AND pn.preferred = 1
    -- Age scope: adolescents and youth only (10-29 inclusive at the encounter
    -- date), matching the tally bands printed on the register. Clients with no
    -- recorded birthdate are excluded, since their age cannot be established.
    WHERE p.birthdate IS NOT NULL
      AND TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(e.encounter_datetime)) BETWEEN 10 AND 29
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    patient_id         = new_row.patient_id,
    uuid               = new_row.uuid,
    visit_date         = new_row.visit_date,
    source_form        = new_row.source_form,
    mrn                = new_row.mrn,
    client_name        = new_row.client_name,
    dob                = new_row.dob,
    sex                = new_row.sex,
    age                = new_row.age,
    marital_status     = new_row.marital_status,
    hiv_test_accepted  = new_row.hiv_test_accepted,
    hiv_test_status    = new_row.hiv_test_status,
    known_hiv_pos_art  = new_row.known_hiv_pos_art,
    target_pop_cat     = new_row.target_pop_cat,
    new_acceptor       = new_row.new_acceptor,
    repeat_acceptor    = new_row.repeat_acceptor,
    contraceptive_code = new_row.contraceptive_code,
    safe_abortion_care = new_row.safe_abortion_care,
    post_abortion_care = new_row.post_abortion_care,
    provider_name      = new_row.provider_name,
    remark             = new_row.remark,
    date_created       = new_row.date_created,
    date_last_modified = new_row.date_last_modified,
    voided             = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _ayh_affected_enc;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_ayh_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed AYH register", CONCAT("Time: ", NOW());
END
