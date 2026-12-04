CREATE PROCEDURE sp_populate_etl_abortion_care_register(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_abortion_care_register in the per-tenant ETL schema
  -- CONCAT(DATABASE(), '_etl') with one row per non-voided "Safe Abortion"
  -- form encounter (uuid 1e55759a-04ca-4c6f-9d26-d7fbf1497e34) that has at
  -- least one obs, of a non-voided patient.
  --
  -- Rebuilds the Safe Abortion encounters sp_etl_find_changed_encounters
  -- returns for last_sync. A full load (last_sync NULL) first empties the table,
  -- so rows of other forms do not survive it.
  --
  -- Register columns from the form:
  --   gestational_age            Current GA: weeks
  --   safe / post abortion care  Service given (checkbox)
  --   diagnosis_reason           Reason for safe abortion, Diagnosis for post
  --                              abortion care (its "Other diagnosis, specify"
  --                              text when Other), and the Post Abortion Care
  --                              diagnosis
  --   evac_mva / _ma / _de       Abortion procedure: Manual Vacuum Aspiration /
  --                              Medical Abortion / Dilation and Evacuation;
  --                              any other procedure is named in evac_other
  --                              (its "Other abortion procedure, specify" text
  --                              when Other). evac_ec has no source and stays
  --                              NULL.
  -- Both "specify" questions save the same concept (37c943fb); each text is
  -- matched to its question by obs.form_namespace_and_path, and a text saved
  -- without a path is used for both.
  --   managed_* / referred /     Managed as: Outpatient / Inpatient / Referred /
  --   counseled                  Counselled
  --   drugs_dose                 each "Medication given" with its "Dose"
  --   new / repeat acceptor      Family planning acceptance
  --   contraceptive_method       Accepted Family Planning methods and Post
  --                              abortion contraceptive method provided
  --   hiv_*                      HIV test acceptance (test or retest), result
  --                              as P / N, post-test counselling, linked to ART
  --   complications              Medical abortion follow-up complications, and
  --                              Death; "No" when Complications is None
  --   death                      Outcome or Complications is Death
  --   other_treatment / code     Other treatment provided, unless None
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form            INT;  -- Safe Abortion form 1e55759a-…
  DECLARE c_service         INT;  -- Service given                     05092384-…
  DECLARE c_ga              INT;  -- Current GA: weeks                 1438
  DECLARE c_gravida         INT;  -- Gravida                           5624
  DECLARE c_para            INT;  -- Para                              ce38ecf3-…
  DECLARE c_abortions       INT;  -- Abortion (number)                 1823
  DECLARE c_reason_safe     INT;  -- Reason for safe abortion          4e701071-…
  DECLARE c_diag_post       INT;  -- Diagnosis for post abortion care  7573565b-…
  DECLARE c_other_text      INT;  -- Other ..., specify                37c943fb-…
  DECLARE c_pac_problem     INT;  -- Post Abortion Care diagnosis      012fad59-…
  DECLARE c_procedure       INT;  -- Abortion procedure                8ecea94d-…
  DECLARE c_managed_as      INT;  -- Managed as                        3f4ac2b6-…
  DECLARE c_drug_group      INT;  -- Drug provided and dose (group)    ab141375-…
  DECLARE c_drug_name       INT;  -- Medication given                  6c122334-…
  DECLARE c_drug_dose       INT;  -- Dose                              dfe0c863-…
  DECLARE c_expressed       INT;  -- Expressed desire for FP           f25650b1-…
  DECLARE c_fp_acceptance   INT;  -- Family planning acceptance        1e6f7081-…
  DECLARE c_fp_method       INT;  -- Accepted Family Planning methods  3b96324b-…
  DECLARE c_pac_method      INT;  -- Post abortion contraceptive method d104e207-…
  DECLARE c_hiv_accepted    INT;  -- HIV test acceptance               d9e0f1a2-…
  DECLARE c_hiv_result      INT;  -- HIV test result                   e16fa844-…
  DECLARE c_hiv_counsel     INT;  -- Result received with counselling  159382
  DECLARE c_hiv_linked      INT;  -- Positive client linked to ART     cb5b81ab-…
  DECLARE c_target_pop      INT;  -- Target population category        b4222c91-…
  DECLARE c_outcome         INT;  -- Outcome of CAC/PAC                1880f095-…
  DECLARE c_complication    INT;  -- Complications (None / Death)      a5e4c8d9-…
  DECLARE c_ma_complication INT;  -- Medical abortion complications    cbbe975d-…
  DECLARE c_other_tx        INT;  -- Other treatment provided          006e477d-…
  DECLARE c_remark          INT;  -- Remarks                           6f789012-…
  DECLARE a_safe            INT;  -- Safe abortion                     55146024-…
  DECLARE a_pac             INT;  -- Post abortion care                40c38364-…
  DECLARE a_mva             INT;  -- Manual Vacuum Aspiration          159728
  DECLARE a_ma              INT;  -- Medical Abortion                  e03a6b8d-…
  DECLARE a_de              INT;  -- Dilation and Evacuation           36b907bb-…
  DECLARE a_proc_other      INT;  -- Other abortion procedures         fdf9bde9-…
  DECLARE a_outpatient      INT;  -- Outpatient                        160542
  DECLARE a_inpatient       INT;  -- Inpatient                         160536
  DECLARE a_referred        INT;  -- Referred                          c4bcc00d-…
  DECLARE a_counselled      INT;  -- Counselled                        7a8169e4-…
  DECLARE a_new             INT;  -- New acceptor                      763a1d59-…
  DECLARE a_repeat          INT;  -- Repeat acceptor                   6bee05c0-…
  DECLARE a_retest          INT;  -- HIV retest accepted               7164cbb2-…
  DECLARE a_positive        INT;  -- Positive                          703
  DECLARE a_negative        INT;  -- Negative                          664
  DECLARE a_death           INT;  -- Death                             160432
  DECLARE a_none            INT;  -- None                              1107
  DECLARE a_other           INT;  -- Other                             5622
  DECLARE a_yes             INT;  -- Yes                               1065

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing abortion care register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = '1e55759a-04ca-4c6f-9d26-d7fbf1497e34' LIMIT 1;

  IF c_form IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_abortion_care_register', 'skipped', 'form uuid 1e55759a-04ca-4c6f-9d26-d7fbf1497e34 (Safe Abortion) not found in form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_service         FROM concept WHERE uuid = '05092384-4e6f-5598-aa79-6192be5de1af' LIMIT 1;

  -- Service given decides the safe / post abortion care columns. If it is
  -- missing although the form is installed, the run is logged as failed.
  IF c_service IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_abortion_care_register', 'failed', 'concept uuid 05092384-4e6f-5598-aa79-6192be5de1af (Service given) not found in concept table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_ga              FROM concept WHERE uuid = '1438AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_gravida         FROM concept WHERE uuid = '5624AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_para            FROM concept WHERE uuid = 'ce38ecf3-10ca-4227-bb48-5db53e9588cd' LIMIT 1;
  SELECT concept_id INTO c_abortions       FROM concept WHERE uuid = '1823AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_reason_safe     FROM concept WHERE uuid = '4e701071-7970-41e8-a9bb-9e977d6e4753' LIMIT 1;
  SELECT concept_id INTO c_diag_post       FROM concept WHERE uuid = '7573565b-d0a4-4c55-aacc-45b4e28c7e72' LIMIT 1;
  SELECT concept_id INTO c_other_text      FROM concept WHERE uuid = '37c943fb-c416-4916-a3b4-fb052d3fe32a' LIMIT 1;
  SELECT concept_id INTO c_pac_problem     FROM concept WHERE uuid = '012fad59-0be6-4472-815a-f0dd3c70f7ac' LIMIT 1;
  SELECT concept_id INTO c_procedure       FROM concept WHERE uuid = '8ecea94d-8884-4e76-bc1c-866686acf6d8' LIMIT 1;
  SELECT concept_id INTO c_managed_as      FROM concept WHERE uuid = '3f4ac2b6-9cda-4032-8ce4-fa732166b1aa' LIMIT 1;
  SELECT concept_id INTO c_drug_group      FROM concept WHERE uuid = 'ab141375-0146-56ba-92cb-235db973a9c9' LIMIT 1;
  SELECT concept_id INTO c_drug_name       FROM concept WHERE uuid = '6c122334-4556-2348-6782-0b12345678ab' LIMIT 1;
  SELECT concept_id INTO c_drug_dose       FROM concept WHERE uuid = 'dfe0c863-4c11-4a34-87da-cb3dc3481ab8' LIMIT 1;
  SELECT concept_id INTO c_expressed       FROM concept WHERE uuid = 'f25650b1-f289-408c-b6aa-c114e554c291' LIMIT 1;
  SELECT concept_id INTO c_fp_acceptance   FROM concept WHERE uuid = '1e6f7081-9203-1234-ef01-56789012345a' LIMIT 1;
  SELECT concept_id INTO c_fp_method       FROM concept WHERE uuid = '3b96324b-c6e9-4361-9709-9f7f25f7c131' LIMIT 1;
  SELECT concept_id INTO c_pac_method      FROM concept WHERE uuid = 'd104e207-545e-4895-8130-f00d361fb3e8' LIMIT 1;
  SELECT concept_id INTO c_hiv_accepted    FROM concept WHERE uuid = 'd9e0f1a2-b3c4-4d5e-af67-8b9c0d1e2f3a' LIMIT 1;
  SELECT concept_id INTO c_hiv_result      FROM concept WHERE uuid = 'e16fa844-c5bf-4a85-9e01-d9a2b1b7528d' LIMIT 1;
  SELECT concept_id INTO c_hiv_counsel     FROM concept WHERE uuid = '159382AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_linked      FROM concept WHERE uuid = 'cb5b81ab-bf37-4e9f-9945-7ca5664edb6c' LIMIT 1;
  SELECT concept_id INTO c_target_pop      FROM concept WHERE uuid = 'b4222c91-c99a-420b-bfe6-b0719cd93c0a' LIMIT 1;
  SELECT concept_id INTO c_outcome         FROM concept WHERE uuid = '1880f095-b88c-4b90-ae1e-3d78023d7cfe' LIMIT 1;
  SELECT concept_id INTO c_complication    FROM concept WHERE uuid = 'a5e4c8d9-7034-4926-86a6-f3f06bc07f96' LIMIT 1;
  SELECT concept_id INTO c_ma_complication FROM concept WHERE uuid = 'cbbe975d-92fe-55f2-841e-587f2b73a088' LIMIT 1;
  SELECT concept_id INTO c_other_tx        FROM concept WHERE uuid = '006e477d-ac4e-40ab-9160-e48cc93d703c' LIMIT 1;
  SELECT concept_id INTO c_remark          FROM concept WHERE uuid = '6f789012-3456-7890-6f78-901234567890' LIMIT 1;
  SELECT concept_id INTO a_safe            FROM concept WHERE uuid = '55146024-766d-42dd-bcc6-985a50faedd0' LIMIT 1;
  SELECT concept_id INTO a_pac             FROM concept WHERE uuid = '40c38364-d773-524a-aa95-dcd0fe39025b' LIMIT 1;
  SELECT concept_id INTO a_mva             FROM concept WHERE uuid = '159728AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ma              FROM concept WHERE uuid = 'e03a6b8d-c209-4570-a663-7398243fb646' LIMIT 1;
  SELECT concept_id INTO a_de              FROM concept WHERE uuid = '36b907bb-680f-492a-8eee-dc67eb341c1b' LIMIT 1;
  SELECT concept_id INTO a_proc_other      FROM concept WHERE uuid = 'fdf9bde9-3564-4a5b-99e8-495e36839229' LIMIT 1;
  SELECT concept_id INTO a_outpatient      FROM concept WHERE uuid = '160542AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_inpatient       FROM concept WHERE uuid = '160536AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_referred        FROM concept WHERE uuid = 'c4bcc00d-14b3-56c3-b572-3f2f631216a7' LIMIT 1;
  SELECT concept_id INTO a_counselled      FROM concept WHERE uuid = '7a8169e4-9060-4a1d-aa33-116629ddd4c8' LIMIT 1;
  SELECT concept_id INTO a_new             FROM concept WHERE uuid = '763a1d59-f3b5-492a-ba63-f0a1562ce441' LIMIT 1;
  SELECT concept_id INTO a_repeat          FROM concept WHERE uuid = '6bee05c0-d9e0-4c5f-9a8a-3cbad70fdc9d' LIMIT 1;
  SELECT concept_id INTO a_retest          FROM concept WHERE uuid = '7164cbb2-bde4-54be-929f-18fed15d8e40' LIMIT 1;
  SELECT concept_id INTO a_positive        FROM concept WHERE uuid = '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_negative        FROM concept WHERE uuid = '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_death           FROM concept WHERE uuid = '160432AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_none            FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_other           FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_yes             FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- A concept missing from this tenant's dictionary becomes -1, which matches
  -- no obs, so its column stays NULL.
  SET c_ga = IFNULL(c_ga, -1);                       SET c_gravida = IFNULL(c_gravida, -1);
  SET c_para = IFNULL(c_para, -1);                   SET c_abortions = IFNULL(c_abortions, -1);
  SET c_reason_safe = IFNULL(c_reason_safe, -1);     SET c_diag_post = IFNULL(c_diag_post, -1);
  SET c_other_text = IFNULL(c_other_text, -1);       SET c_pac_problem = IFNULL(c_pac_problem, -1);
  SET c_procedure = IFNULL(c_procedure, -1);         SET c_managed_as = IFNULL(c_managed_as, -1);
  SET c_drug_group = IFNULL(c_drug_group, -1);       SET c_drug_name = IFNULL(c_drug_name, -1);
  SET c_drug_dose = IFNULL(c_drug_dose, -1);         SET c_expressed = IFNULL(c_expressed, -1);
  SET c_fp_acceptance = IFNULL(c_fp_acceptance, -1); SET c_fp_method = IFNULL(c_fp_method, -1);
  SET c_pac_method = IFNULL(c_pac_method, -1);       SET c_hiv_accepted = IFNULL(c_hiv_accepted, -1);
  SET c_hiv_result = IFNULL(c_hiv_result, -1);       SET c_hiv_counsel = IFNULL(c_hiv_counsel, -1);
  SET c_hiv_linked = IFNULL(c_hiv_linked, -1);       SET c_target_pop = IFNULL(c_target_pop, -1);
  SET c_outcome = IFNULL(c_outcome, -1);             SET c_complication = IFNULL(c_complication, -1);
  SET c_ma_complication = IFNULL(c_ma_complication, -1);
  SET c_other_tx = IFNULL(c_other_tx, -1);           SET c_remark = IFNULL(c_remark, -1);
  SET a_safe = IFNULL(a_safe, -1);                   SET a_pac = IFNULL(a_pac, -1);
  SET a_mva = IFNULL(a_mva, -1);                     SET a_ma = IFNULL(a_ma, -1);
  SET a_de = IFNULL(a_de, -1);                       SET a_proc_other = IFNULL(a_proc_other, -1);
  SET a_outpatient = IFNULL(a_outpatient, -1);       SET a_inpatient = IFNULL(a_inpatient, -1);
  SET a_referred = IFNULL(a_referred, -1);           SET a_counselled = IFNULL(a_counselled, -1);
  SET a_new = IFNULL(a_new, -1);                     SET a_repeat = IFNULL(a_repeat, -1);
  SET a_retest = IFNULL(a_retest, -1);               SET a_positive = IFNULL(a_positive, -1);
  SET a_negative = IFNULL(a_negative, -1);           SET a_death = IFNULL(a_death, -1);
  SET a_none = IFNULL(a_none, -1);                   SET a_other = IFNULL(a_other, -1);
  SET a_yes = IFNULL(a_yes, -1);

  -- Safe Abortion encounters to rebuild.
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT INTO _etl_forms (form_id) VALUES (c_form);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_abortion_care_register');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_abortion_care_register r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_abortion_care_register (
    encounter_id, patient_id, uuid, visit_date,
    mrn, age,
    gestational_age, gravida, para, prev_abortions,
    safe_abortion_care, post_abortion_care, diagnosis_reason,
    evac_mva, evac_ec, evac_ma, evac_de, evac_other,
    managed_outpatient, managed_inpatient, referred, drugs_dose,
    counseled, expressed_desire, new_acceptor, repeat_acceptor, contraceptive_method,
    hiv_test_accepted, target_population, hiv_test_result, hiv_posttest_counsel, hiv_linked_art,
    complications, death, other_treatment, other_service_code, remarks, provider_name,
    date_created, date_last_modified, voided
  )
  SELECT
    c.encounter_id,
    c.patient_id,
    e.uuid,
    fn_local_date(e.encounter_datetime) AS visit_date,
    (SELECT hid.identifier FROM patient_identifier hid
       WHERE hid.patient_id = c.patient_id AND hid.voided = 0
         AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
       ORDER BY hid.preferred DESC, hid.patient_identifier_id
       LIMIT 1) AS mrn,
    TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(e.encounter_datetime)) AS age,
    c.gestational_age, c.gravida, c.para, c.prev_abortions,
    c.safe_abortion_care, c.post_abortion_care,
    NULLIF(TRIM(CONCAT_WS(''; '', c.reason_safe,
                          IF(c.diag_post_other = 1, COALESCE(c.diag_other_text, c.diag_post), c.diag_post),
                          c.pac_problem)), '''') AS diagnosis_reason,
    c.evac_mva, NULL AS evac_ec, c.evac_ma, c.evac_de,
    IF(c.procedure_other = 1, COALESCE(c.procedure_other_text, c.procedure_name), c.procedure_name) AS evac_other,
    c.managed_outpatient, c.managed_inpatient, c.referred,
    (SELECT GROUP_CONCAT(NULLIF(TRIM(CONCAT_WS('' '', dn.value_text, dd.value_text)), '''')
                         ORDER BY g.obs_id SEPARATOR '', '')
       FROM obs g
       LEFT JOIN obs dn ON dn.obs_group_id = g.obs_id AND dn.voided = 0 AND dn.concept_id = ', c_drug_name, '
       LEFT JOIN obs dd ON dd.obs_group_id = g.obs_id AND dd.voided = 0 AND dd.concept_id = ', c_drug_dose, '
      WHERE g.encounter_id = c.encounter_id AND g.voided = 0 AND g.concept_id = ', c_drug_group, ') AS drugs_dose,
    c.counseled, c.expressed_desire, c.new_acceptor, c.repeat_acceptor, c.contraceptive_method,
    c.hiv_test_accepted, c.target_population, c.hiv_test_result, c.hiv_posttest_counsel, c.hiv_linked_art,
    COALESCE(NULLIF(TRIM(CONCAT_WS('', '', c.ma_complications, IF(c.complication_death = 1, ''Death'', NULL))), ''''),
             IF(c.complication_none = 1, ''No'', NULL)) AS complications,
    IF(c.outcome_death = 1 OR c.complication_death = 1, _utf8mb4 0xE2889A, NULL) AS death,
    c.other_treatment, c.other_service_code, c.remark AS remarks,
    (SELECT TRIM(CONCAT_WS('' '', prov_pn.given_name, prov_pn.family_name))
       FROM encounter_provider ep
       INNER JOIN provider prov ON prov.provider_id = ep.provider_id
       LEFT JOIN person_name prov_pn ON prov_pn.person_id = prov.person_id AND prov_pn.voided = 0 AND prov_pn.preferred = 1
       WHERE ep.encounter_id = c.encounter_id AND ep.voided = 0
       ORDER BY ep.encounter_provider_id
       LIMIT 1) AS provider_name,
    e.date_created,
    IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
    0 AS voided
  FROM (
    SELECT
      e.encounter_id,
      e.patient_id,
      MAX(IF(o.concept_id = ', c_ga,        ', FLOOR(o.value_numeric), NULL)) AS gestational_age,
      MAX(IF(o.concept_id = ', c_gravida,   ', FLOOR(o.value_numeric), NULL)) AS gravida,
      MAX(IF(o.concept_id = ', c_para,      ', FLOOR(o.value_numeric), NULL)) AS para,
      MAX(IF(o.concept_id = ', c_abortions, ', FLOOR(o.value_numeric), NULL)) AS prev_abortions,
      MAX(IF(o.concept_id = ', c_service, ' AND o.value_coded = ', a_safe, ', _utf8mb4 0xE2889A, NULL)) AS safe_abortion_care,
      MAX(IF(o.concept_id = ', c_service, ' AND o.value_coded = ', a_pac,  ', _utf8mb4 0xE2889A, NULL)) AS post_abortion_care,
      MAX(IF(o.concept_id = ', c_reason_safe, ', cn.name, NULL)) AS reason_safe,
      MAX(IF(o.concept_id = ', c_diag_post,   ', cn.name, NULL)) AS diag_post,
      MAX(o.concept_id = ', c_diag_post, ' AND o.value_coded = ', a_other, ') AS diag_post_other,
      MAX(IF(o.concept_id = ', c_other_text, ' AND (o.form_namespace_and_path IS NULL
             OR o.form_namespace_and_path LIKE ''%postAbortionDiagnosisOther''), o.value_text, NULL)) AS diag_other_text,
      MAX(IF(o.concept_id = ', c_other_text, ' AND (o.form_namespace_and_path IS NULL
             OR o.form_namespace_and_path LIKE ''%abortionProcedureOther''), o.value_text, NULL)) AS procedure_other_text,
      MAX(IF(o.concept_id = ', c_pac_problem, ', cn.name, NULL)) AS pac_problem,
      MAX(IF(o.concept_id = ', c_procedure, ' AND o.value_coded = ', a_mva, ', _utf8mb4 0xE2889A, NULL)) AS evac_mva,
      MAX(IF(o.concept_id = ', c_procedure, ' AND o.value_coded = ', a_ma,  ', _utf8mb4 0xE2889A, NULL)) AS evac_ma,
      MAX(IF(o.concept_id = ', c_procedure, ' AND o.value_coded = ', a_de,  ', _utf8mb4 0xE2889A, NULL)) AS evac_de,
      MAX(IF(o.concept_id = ', c_procedure, ' AND o.value_coded NOT IN (', a_mva, ', ', a_ma, ', ', a_de, '), cn.name, NULL)) AS procedure_name,
      MAX(o.concept_id = ', c_procedure, ' AND o.value_coded = ', a_proc_other, ') AS procedure_other,
      MAX(IF(o.concept_id = ', c_managed_as, ' AND o.value_coded = ', a_outpatient, ', _utf8mb4 0xE2889A, NULL)) AS managed_outpatient,
      MAX(IF(o.concept_id = ', c_managed_as, ' AND o.value_coded = ', a_inpatient,  ', _utf8mb4 0xE2889A, NULL)) AS managed_inpatient,
      MAX(IF(o.concept_id = ', c_managed_as, ' AND o.value_coded = ', a_referred,   ', _utf8mb4 0xE2889A, NULL)) AS referred,
      MAX(IF(o.concept_id = ', c_managed_as, ' AND o.value_coded = ', a_counselled, ', _utf8mb4 0xE2889A, NULL)) AS counseled,
      MAX(IF(o.concept_id = ', c_expressed, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS expressed_desire,
      MAX(IF(o.concept_id = ', c_fp_acceptance, ' AND o.value_coded = ', a_new,    ', _utf8mb4 0xE2889A, NULL)) AS new_acceptor,
      MAX(IF(o.concept_id = ', c_fp_acceptance, ' AND o.value_coded = ', a_repeat, ', _utf8mb4 0xE2889A, NULL)) AS repeat_acceptor,
      GROUP_CONCAT(DISTINCT IF(o.concept_id IN (', c_fp_method, ', ', c_pac_method, '), cn.name, NULL) SEPARATOR '', '') AS contraceptive_method,
      MAX(IF(o.concept_id = ', c_hiv_accepted, ' AND o.value_coded IN (', a_yes, ', ', a_retest, '), _utf8mb4 0xE2889A, NULL)) AS hiv_test_accepted,
      GROUP_CONCAT(DISTINCT IF(o.concept_id = ', c_target_pop, ', cn.name, NULL) SEPARATOR '', '') AS target_population,
      MAX(IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_positive, ', ''P'',
          IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_negative, ', ''N'', NULL))) AS hiv_test_result,
      MAX(IF(o.concept_id = ', c_hiv_counsel, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_posttest_counsel,
      MAX(IF(o.concept_id = ', c_hiv_linked,  ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_linked_art,
      GROUP_CONCAT(DISTINCT IF(o.concept_id = ', c_ma_complication, ', cn.name, NULL) SEPARATOR '', '') AS ma_complications,
      MAX(o.concept_id = ', c_complication, ' AND o.value_coded = ', a_death, ') AS complication_death,
      MAX(o.concept_id = ', c_complication, ' AND o.value_coded = ', a_none,  ') AS complication_none,
      MAX(o.concept_id = ', c_outcome,      ' AND o.value_coded = ', a_death, ') AS outcome_death,
      MAX(IF(o.concept_id = ', c_other_tx, ' AND o.value_coded <> ', a_none, ', _utf8mb4 0xE2889A, NULL)) AS other_treatment,
      MAX(IF(o.concept_id = ', c_other_tx, ' AND o.value_coded <> ', a_none, ', cn.name, NULL)) AS other_service_code,
      MAX(IF(o.concept_id = ', c_remark, ', o.value_text, NULL)) AS remark
    FROM encounter e
    INNER JOIN _etl_changed_enc a ON a.encounter_id = e.encounter_id
    INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = ''en'' AND cn.concept_name_type = ''FULLY_SPECIFIED''
    WHERE e.voided = 0
      AND e.form_id = ', c_form, '
    GROUP BY e.encounter_id, e.patient_id
  ) c
  INNER JOIN encounter e  ON e.encounter_id = c.encounter_id
  INNER JOIN patient pt   ON pt.patient_id = c.patient_id AND pt.voided = 0
  INNER JOIN person p     ON p.person_id = c.patient_id AND p.voided = 0');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_abortion_care_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed abortion care register", CONCAT("Time: ", NOW());
END
