CREATE PROCEDURE sp_populate_etl_abortion_care_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Comprehensive Abortion Care" (uuid
  -- 68bd7f46-177c-44b3-a6fa-0ef05b32d89b). One CAC visit = one encounter = one
  -- register row, so this is a per-encounter pivot (no per-patient
  -- denormalization, unlike the ANC register).
  --
  -- Concepts are resolved from uuid -> concept_id at runtime to avoid
  -- hardcoding numeric ids that may differ per tenant dictionary.
  --
  -- Affected-encounter detection is scoped to encounter.form_id of the CAC form
  -- so a shared concept reused on another form cannot leak non-CAC encounters
  -- into the register. mrn and provider_name are pulled via single-row
  -- correlated subqueries (ORDER BY ... LIMIT 1) so multiple identifiers or
  -- encounter providers cannot multiply the row.
  --
  -- Several paper columns map to a SINGLE coded obs whose answer drives a row
  -- of tick columns (Type of uterine evacuation -> MVA/E&C/MA/D&E/Other;
  -- Managed as -> Outpatient/Inpatient). For those we compare the coded answer
  -- to the specific answer concept and emit a tick ("√") / blank.
  --
  -- Paper-register columns 8 (No. of previous abortions) and 29 (HIV test
  -- received with post test counseling) have no source field on the current
  -- form and are written as NULL (see sp_init_etl).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form           INT;  -- Comprehensive Abortion Care form 68bd7f46-…
  -- form obs concepts (resolved from uuids)
  DECLARE c_ga             INT;  -- Gestational Age            163166
  DECLARE c_gravida        INT;  -- Gravida                    5624
  DECLARE c_para           INT;  -- Para                       1053
  DECLARE c_safe_abortion  INT;  -- Safe abortion care        9fa62b0c-…
  DECLARE c_pac_diagnosis  INT;  -- Post abortion diagnosis text 159395
  DECLARE c_reason_safe    INT;  -- Reason for safe abortion   164822
  DECLARE c_diag_post      INT;  -- Diagnosis for post abortion 7573565b-…
  DECLARE c_evacuation     INT;  -- Type of Evacuation         38e93ecf-…
  DECLARE c_managed_as     INT;  -- Managed as                 3f4ac2b6-…
  DECLARE c_referred       INT;  -- Referred                   fa19d295-…
  DECLARE c_drugs          INT;  -- Drugs provided / dose      161011
  DECLARE c_counseled      INT;  -- Counseled                  7bc166a9-…
  DECLARE c_expressed      INT;  -- Expressed desire           f25650b1-…
  DECLARE c_new_acceptor   INT;  -- New acceptor               2be23aea-…
  DECLARE c_repeat_accept  INT;  -- Repeat acceptor            5ccacd55-…
  DECLARE c_contraceptive  INT;  -- Contraceptive provided     d104e207-…
  DECLARE c_hiv_accepted   INT;  -- HIV test accepted          238bf262-…
  DECLARE c_target_pop     INT;  -- Target population          b4222c91-…
  DECLARE c_hiv_result     INT;  -- HIV test result            f1871e41-…
  DECLARE c_hiv_linked     INT;  -- HIV positive linked to ART cb5b81ab-…
  DECLARE c_complication   INT;  -- Complication               07b99e83-…
  DECLARE c_compl_specify  INT;  -- If yes specify             d5150c55-…
  DECLARE c_died           INT;  -- Died                       108df4bb-…
  DECLARE c_other_tx       INT;  -- Other treatment provided   b2788bd8-…
  DECLARE c_other_service  INT;  -- If other service provided  006e477d-…
  DECLARE c_remark         INT;  -- Remark                     160632
  -- specific answer concepts for the coded tick columns
  DECLARE a_evac_mva       INT;  -- MVA                        159728
  DECLARE a_evac_ec        INT;  -- E & C                      36b907bb-…
  DECLARE a_evac_ma        INT;  -- MA                         e03a6b8d-…
  DECLARE a_evac_de        INT;  -- D & C                      1637
  DECLARE a_managed_out    INT;  -- Outpatient                 160542
  DECLARE a_managed_in     INT;  -- Inpatient                  160536
  DECLARE a_yes            INT;  -- Yes                        1065

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing abortion care register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = '68bd7f46-177c-44b3-a6fa-0ef05b32d89b' LIMIT 1;

  SELECT concept_id INTO c_ga            FROM concept WHERE uuid = '163166AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_gravida       FROM concept WHERE uuid = '5624AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_para          FROM concept WHERE uuid = '1053AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_safe_abortion FROM concept WHERE uuid = '9fa62b0c-9677-482e-9228-521e30e51484' LIMIT 1;
  SELECT concept_id INTO c_pac_diagnosis FROM concept WHERE uuid = '159395AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_reason_safe   FROM concept WHERE uuid = '164822AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_diag_post     FROM concept WHERE uuid = '7573565b-d0a4-4c55-aacc-45b4e28c7e72' LIMIT 1;
  SELECT concept_id INTO c_evacuation    FROM concept WHERE uuid = '38e93ecf-2867-487a-8778-b0429fce9d17' LIMIT 1;
  SELECT concept_id INTO c_managed_as    FROM concept WHERE uuid = '3f4ac2b6-9cda-4032-8ce4-fa732166b1aa' LIMIT 1;
  SELECT concept_id INTO c_referred      FROM concept WHERE uuid = 'fa19d295-73cc-4aa5-beb7-f317aa08ce2b' LIMIT 1;
  SELECT concept_id INTO c_drugs         FROM concept WHERE uuid = '161011AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_counseled     FROM concept WHERE uuid = '7bc166a9-8806-4305-9e9b-e4c55f235d0d' LIMIT 1;
  SELECT concept_id INTO c_expressed     FROM concept WHERE uuid = 'f25650b1-f289-408c-b6aa-c114e554c291' LIMIT 1;
  SELECT concept_id INTO c_new_acceptor  FROM concept WHERE uuid = '2be23aea-1f11-4db2-ae34-076ef078c5ff' LIMIT 1;
  SELECT concept_id INTO c_repeat_accept FROM concept WHERE uuid = '5ccacd55-66c4-4e69-949b-4944421780e1' LIMIT 1;
  SELECT concept_id INTO c_contraceptive FROM concept WHERE uuid = 'd104e207-545e-4895-8130-f00d361fb3e8' LIMIT 1;
  SELECT concept_id INTO c_hiv_accepted  FROM concept WHERE uuid = '238bf262-1226-4d31-81ac-e81142a98d9f' LIMIT 1;
  SELECT concept_id INTO c_target_pop    FROM concept WHERE uuid = 'b4222c91-c99a-420b-bfe6-b0719cd93c0a' LIMIT 1;
  SELECT concept_id INTO c_hiv_result    FROM concept WHERE uuid = 'f1871e41-8238-4c06-9944-b367ac2aea42' LIMIT 1;
  SELECT concept_id INTO c_hiv_linked    FROM concept WHERE uuid = 'cb5b81ab-bf37-4e9f-9945-7ca5664edb6c' LIMIT 1;
  SELECT concept_id INTO c_complication  FROM concept WHERE uuid = '07b99e83-e0dc-487a-8cf1-6ef1260f141a' LIMIT 1;
  SELECT concept_id INTO c_compl_specify FROM concept WHERE uuid = 'd5150c55-988a-4bf8-83dd-284e58cc65d6' LIMIT 1;
  SELECT concept_id INTO c_died          FROM concept WHERE uuid = '108df4bb-1b8e-4047-8c4b-7dc7eae196a1' LIMIT 1;
  SELECT concept_id INTO c_other_tx      FROM concept WHERE uuid = 'b2788bd8-6891-4f43-8e4e-0ad4ce0c9fcd' LIMIT 1;
  SELECT concept_id INTO c_other_service FROM concept WHERE uuid = '006e477d-ac4e-40ab-9160-e48cc93d703c' LIMIT 1;
  SELECT concept_id INTO c_remark        FROM concept WHERE uuid = '160632AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Guard: the form's encounter-anchor concept set is what the affected-patient
  -- detection and HAVING filter rely on. If the Type of Evacuation concept (a
  -- core, always-present field) is absent the form is not installed; the run is skipped and logged.
  IF c_evacuation IS NULL THEN
    CALL sp_etl_log_skipped('etl_abortion_care_register', 'concept uuid 38e93ecf-2867-487a-8778-b0429fce9d17 (Type of Evacuation) not found in concept table');
    LEAVE proc;
  END IF;

  -- Guard: the register is scoped to the Comprehensive Abortion Care form so a
  -- shared concept (e.g. Type of Evacuation) reused on another form/encounter
  -- type cannot leak non-CAC encounters into the register. If the form is not
  -- installed, the run is skipped and logged rather than building from every
  -- encounter.
  IF c_form IS NULL THEN
    CALL sp_etl_log_skipped('etl_abortion_care_register', 'form uuid 68bd7f46-177c-44b3-a6fa-0ef05b32d89b (Comprehensive Abortion Care) not found in form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO a_evac_mva    FROM concept WHERE uuid = '159728AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_evac_ec     FROM concept WHERE uuid = '36b907bb-680f-492a-8eee-dc67eb341c1b' LIMIT 1;
  SELECT concept_id INTO a_evac_ma     FROM concept WHERE uuid = 'e03a6b8d-c209-4570-a663-7398243fb646' LIMIT 1;
  SELECT concept_id INTO a_evac_de     FROM concept WHERE uuid = '1637AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_managed_out FROM concept WHERE uuid = '160542AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_managed_in  FROM concept WHERE uuid = '160536AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_yes         FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the dynamic
  -- INSERT below. A NULL inlined via CONCAT would make the whole statement NULL,
  -- so PREPARE would fail with a syntax error and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column. The
  -- evacuation anchor keeps its own fail-fast guard above.
  SET c_ga            = IFNULL(c_ga, -1);
  SET c_gravida       = IFNULL(c_gravida, -1);
  SET c_para          = IFNULL(c_para, -1);
  SET c_safe_abortion = IFNULL(c_safe_abortion, -1);
  SET c_pac_diagnosis = IFNULL(c_pac_diagnosis, -1);
  SET c_reason_safe   = IFNULL(c_reason_safe, -1);
  SET c_diag_post     = IFNULL(c_diag_post, -1);
  SET c_managed_as    = IFNULL(c_managed_as, -1);
  SET c_referred      = IFNULL(c_referred, -1);
  SET c_drugs         = IFNULL(c_drugs, -1);
  SET c_counseled     = IFNULL(c_counseled, -1);
  SET c_expressed     = IFNULL(c_expressed, -1);
  SET c_new_acceptor  = IFNULL(c_new_acceptor, -1);
  SET c_repeat_accept = IFNULL(c_repeat_accept, -1);
  SET c_contraceptive = IFNULL(c_contraceptive, -1);
  SET c_hiv_accepted  = IFNULL(c_hiv_accepted, -1);
  SET c_target_pop    = IFNULL(c_target_pop, -1);
  SET c_hiv_result    = IFNULL(c_hiv_result, -1);
  SET c_hiv_linked    = IFNULL(c_hiv_linked, -1);
  SET c_complication  = IFNULL(c_complication, -1);
  SET c_compl_specify = IFNULL(c_compl_specify, -1);
  SET c_died          = IFNULL(c_died, -1);
  SET c_other_tx      = IFNULL(c_other_tx, -1);
  SET c_other_service = IFNULL(c_other_service, -1);
  SET c_remark        = IFNULL(c_remark, -1);
  SET a_evac_mva      = IFNULL(a_evac_mva, -1);
  SET a_evac_ec       = IFNULL(a_evac_ec, -1);
  SET a_evac_ma       = IFNULL(a_evac_ma, -1);
  SET a_evac_de       = IFNULL(a_evac_de, -1);
  SET a_managed_out   = IFNULL(a_managed_out, -1);
  SET a_managed_in    = IFNULL(a_managed_in, -1);
  SET a_yes           = IFNULL(a_yes, -1);

  -- Affected encounters: any CAC encounter whose obs (anchored on the
  -- evacuation concept presence on the encounter) changed since last_sync. We
  -- delete + rebuild per affected ENCOUNTER, so editing an obs recomputes the
  -- whole row.
  DROP TEMPORARY TABLE IF EXISTS _cac_affected_enc;
  CREATE TEMPORARY TABLE _cac_affected_enc (encounter_id INT(11) PRIMARY KEY);

  INSERT INTO _cac_affected_enc (encounter_id)
  SELECT DISTINCT e.encounter_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id = c_form
    AND o.concept_id = c_evacuation
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_abortion_care_register r ',
                  'INNER JOIN _cac_affected_enc a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-encounter rebuild. The INSERT is wrapped in dynamic SQL only to
  -- template the ETL target schema; concept ids are inlined via CONCAT. Literal
  -- single quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE
  -- uses a derived-table alias (new_row) instead of the deprecated VALUES().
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
  SELECT * FROM (
    SELECT
      c.encounter_id,
      c.patient_id,
      e.uuid,
      fn_local_date(e.encounter_datetime)                                      AS visit_date,
      (SELECT hid.identifier FROM patient_identifier hid
         WHERE hid.patient_id = c.patient_id AND hid.voided = 0
           AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
         ORDER BY hid.preferred DESC, hid.patient_identifier_id
         LIMIT 1)                                                     AS mrn,
      TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(e.encounter_datetime))    AS age,
      c.gestational_age,
      c.gravida,
      c.para,
      NULL AS prev_abortions,                                         -- col 8: no source
      c.safe_abortion_care,
      IF(c.diag_post IS NOT NULL OR c.pac_diagnosis IS NOT NULL, _utf8mb4 0xE2889A, NULL) AS post_abortion_care,
      TRIM(CONCAT_WS('' '', c.reason_safe, c.diag_post, c.pac_diagnosis)) AS diagnosis_reason,
      c.evac_mva, c.evac_ec, c.evac_ma, c.evac_de, c.evac_other,
      c.managed_outpatient, c.managed_inpatient, c.referred, c.drugs_dose,
      c.counseled, c.expressed_desire, c.new_acceptor, c.repeat_acceptor, c.contraceptive_method,
      c.hiv_test_accepted, c.target_population, c.hiv_test_result,
      NULL AS hiv_posttest_counsel,                                   -- col 29: no source
      c.hiv_linked_art,
      TRIM(CONCAT_WS('' '', c.complication, c.compl_specify))         AS complications,
      c.died AS death, c.other_treatment, c.other_service_code, c.remark AS remarks,
      (SELECT TRIM(CONCAT_WS('' '', prov_pn.given_name, prov_pn.family_name))
         FROM encounter_provider ep
         INNER JOIN provider prov ON prov.provider_id = ep.provider_id
         LEFT JOIN person_name prov_pn ON prov_pn.person_id = prov.person_id AND prov_pn.voided = 0 AND prov_pn.preferred = 1
         WHERE ep.encounter_id = c.encounter_id AND ep.voided = 0
         ORDER BY ep.encounter_provider_id
         LIMIT 1)                                                     AS provider_name,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.encounter_id,
        e.patient_id,
        MAX(IF(o.concept_id = ', c_ga,            ', o.value_numeric, NULL)) AS gestational_age,
        MAX(IF(o.concept_id = ', c_gravida,       ', o.value_numeric, NULL)) AS gravida,
        MAX(IF(o.concept_id = ', c_para,          ', o.value_numeric, NULL)) AS para,
        MAX(IF(o.concept_id = ', c_safe_abortion, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS safe_abortion_care,
        MAX(IF(o.concept_id = ', c_reason_safe,   ', cn.name, NULL)) AS reason_safe,
        MAX(IF(o.concept_id = ', c_diag_post,     ', cn.name, NULL)) AS diag_post,
        MAX(IF(o.concept_id = ', c_pac_diagnosis, ', o.value_text, NULL)) AS pac_diagnosis,
        MAX(IF(o.concept_id = ', c_evacuation,    ' AND o.value_coded = ', a_evac_mva, ', _utf8mb4 0xE2889A, NULL)) AS evac_mva,
        MAX(IF(o.concept_id = ', c_evacuation,    ' AND o.value_coded = ', a_evac_ec,  ', _utf8mb4 0xE2889A, NULL)) AS evac_ec,
        MAX(IF(o.concept_id = ', c_evacuation,    ' AND o.value_coded = ', a_evac_ma,  ', _utf8mb4 0xE2889A, NULL)) AS evac_ma,
        MAX(IF(o.concept_id = ', c_evacuation,    ' AND o.value_coded = ', a_evac_de,  ', _utf8mb4 0xE2889A, NULL)) AS evac_de,
        MAX(IF(o.concept_id = ', c_evacuation,    ' AND o.value_coded NOT IN (', a_evac_mva, ', ', a_evac_ec, ', ', a_evac_ma, ', ', a_evac_de, '), cn.name, NULL)) AS evac_other,
        MAX(IF(o.concept_id = ', c_managed_as,    ' AND o.value_coded = ', a_managed_out, ', _utf8mb4 0xE2889A, NULL)) AS managed_outpatient,
        MAX(IF(o.concept_id = ', c_managed_as,    ' AND o.value_coded = ', a_managed_in,  ', _utf8mb4 0xE2889A, NULL)) AS managed_inpatient,
        MAX(IF(o.concept_id = ', c_referred,      ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS referred,
        MAX(IF(o.concept_id = ', c_drugs,         ', o.value_text, NULL)) AS drugs_dose,
        MAX(IF(o.concept_id = ', c_counseled,     ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS counseled,
        MAX(IF(o.concept_id = ', c_expressed,     ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS expressed_desire,
        MAX(IF(o.concept_id = ', c_new_acceptor,  ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS new_acceptor,
        MAX(IF(o.concept_id = ', c_repeat_accept, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS repeat_acceptor,
        GROUP_CONCAT(DISTINCT IF(o.concept_id = ', c_contraceptive, ', cn.name, NULL) SEPARATOR '', '') AS contraceptive_method,
        MAX(IF(o.concept_id = ', c_hiv_accepted,  ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_test_accepted,
        GROUP_CONCAT(DISTINCT IF(o.concept_id = ', c_target_pop, ', cn.name, NULL) SEPARATOR '', '') AS target_population,
        MAX(IF(o.concept_id = ', c_hiv_result,    ', cn.name, NULL)) AS hiv_test_result,
        MAX(IF(o.concept_id = ', c_hiv_linked,    ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_linked_art,
        MAX(IF(o.concept_id = ', c_complication,  ' AND o.value_coded = ', a_yes, ', ''Yes'', NULL)) AS complication,
        MAX(IF(o.concept_id = ', c_compl_specify, ', o.value_text, NULL)) AS compl_specify,
        MAX(IF(o.concept_id = ', c_died,          ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS died,
        MAX(IF(o.concept_id = ', c_other_tx,      ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS other_treatment,
        MAX(IF(o.concept_id = ', c_other_service, ', cn.name, NULL)) AS other_service_code,
        MAX(IF(o.concept_id = ', c_remark,        ', o.value_text, NULL)) AS remark
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = ''en'' AND cn.concept_name_type = ''FULLY_SPECIFIED''
      WHERE e.voided = 0
        AND e.encounter_id IN (SELECT encounter_id FROM _cac_affected_enc)
      GROUP BY e.encounter_id, e.patient_id
    ) c
    INNER JOIN encounter e ON e.encounter_id = c.encounter_id
    INNER JOIN person p    ON p.person_id = c.patient_id AND p.voided = 0
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    patient_id           = new_row.patient_id,
    uuid                 = new_row.uuid,
    visit_date           = new_row.visit_date,
    mrn                  = new_row.mrn,
    age                  = new_row.age,
    gestational_age      = new_row.gestational_age,
    gravida              = new_row.gravida,
    para                 = new_row.para,
    safe_abortion_care   = new_row.safe_abortion_care,
    post_abortion_care   = new_row.post_abortion_care,
    diagnosis_reason     = new_row.diagnosis_reason,
    evac_mva             = new_row.evac_mva,
    evac_ec              = new_row.evac_ec,
    evac_ma              = new_row.evac_ma,
    evac_de              = new_row.evac_de,
    evac_other           = new_row.evac_other,
    managed_outpatient   = new_row.managed_outpatient,
    managed_inpatient    = new_row.managed_inpatient,
    referred             = new_row.referred,
    drugs_dose           = new_row.drugs_dose,
    counseled            = new_row.counseled,
    expressed_desire     = new_row.expressed_desire,
    new_acceptor         = new_row.new_acceptor,
    repeat_acceptor      = new_row.repeat_acceptor,
    contraceptive_method = new_row.contraceptive_method,
    hiv_test_accepted    = new_row.hiv_test_accepted,
    target_population    = new_row.target_population,
    hiv_test_result      = new_row.hiv_test_result,
    hiv_linked_art       = new_row.hiv_linked_art,
    complications        = new_row.complications,
    death                = new_row.death,
    other_treatment      = new_row.other_treatment,
    other_service_code   = new_row.other_service_code,
    remarks              = new_row.remarks,
    provider_name        = new_row.provider_name,
    date_created         = new_row.date_created,
    date_last_modified   = new_row.date_last_modified,
    voided               = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _cac_affected_enc;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_abortion_care_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed abortion care register", CONCAT("Time: ", NOW());
END
