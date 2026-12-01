CREATE PROCEDURE sp_populate_etl_central_triage(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_central_triage in the per-tenant ETL schema
  -- CONCAT(DATABASE(), '_etl') with one row per non-voided "Central Triage
  -- Form" encounter (uuid ff723d59-0650-4b84-858d-c1045b690683) of a
  -- non-voided patient.
  --
  -- Rebuilds every Central Triage encounter whose encounter, obs, person or
  -- patient changed since last_sync (all encounters when last_sync is NULL):
  -- its row is deleted, then re-inserted unless the encounter or patient is
  -- voided. Each column holds the encounter's latest non-voided obs of its
  -- concept.
  --
  -- When the form is not installed, logs etl_central_triage as 'skipped' and
  -- returns without error.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE missing_concepts VARCHAR(255);
  DECLARE latest_obs TEXT;      -- latest obs value of concept @c@ in encounter e
  DECLARE latest_yes_no TEXT;   -- latest_obs of a Yes/No concept, as 'Yes' / 'No'
  DECLARE c_form          INT;  -- Central Triage Form ff723d59-…
  DECLARE c_sbp           INT;  -- Systolic BP 5085
  DECLARE c_dbp           INT;  -- Diastolic BP 5086
  DECLARE c_rbs           INT;  -- RBS 887
  DECLARE c_known_htn     INT;  -- Is the patient a known hypertensive? c371c980-…
  DECLARE c_dm_eligible   INT;  -- Eligible for DM screening? 9cc79344-…
  DECLARE c_was_referred  INT;  -- Was the patient referred? 58900112-…
  DECLARE c_yes           INT;  -- Yes 1065
  DECLARE c_no            INT;  -- No 1066

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing Central Triage", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = 'ff723d59-0650-4b84-858d-c1045b690683' LIMIT 1;

  IF c_form IS NULL THEN
    SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
      '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
      'VALUES (''etl_central_triage'', ''skipped'', NOW(), 0, 0) ',
      'ON DUPLICATE KEY UPDATE sync_status = ''skipped'', last_sync = NOW(), ',
      'duration_ms = 0, records_processed = 0');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
    SELECT "Skipped Central Triage: form ff723d59-0650-4b84-858d-c1045b690683 not found", CONCAT("Time: ", NOW());
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_sbp          FROM concept WHERE uuid = '5085AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_dbp          FROM concept WHERE uuid = '5086AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_rbs          FROM concept WHERE uuid = '887AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_known_htn    FROM concept WHERE uuid = 'c371c980-1bca-409b-a2e6-63dea754765e' LIMIT 1;
  SELECT concept_id INTO c_dm_eligible  FROM concept WHERE uuid = '9cc79344-33af-5936-a99e-c742e7bd995b' LIMIT 1;
  SELECT concept_id INTO c_was_referred FROM concept WHERE uuid = '58900112-2334-0126-4560-2345f0123456' LIMIT 1;
  SELECT concept_id INTO c_yes          FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_no           FROM concept WHERE uuid = '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Reports the concepts this tenant's dictionary lacks. Each becomes -1,
  -- which matches no obs, so its column stays NULL.
  SET missing_concepts = CONCAT_WS(', ',
    IF(c_sbp          IS NULL, 'Systolic BP 5085', NULL),
    IF(c_dbp          IS NULL, 'Diastolic BP 5086', NULL),
    IF(c_rbs          IS NULL, 'RBS 887', NULL),
    IF(c_known_htn    IS NULL, 'Known hypertensive c371c980', NULL),
    IF(c_dm_eligible  IS NULL, 'Eligible for DM screening 9cc79344', NULL),
    IF(c_was_referred IS NULL, 'Was the patient referred 58900112', NULL),
    IF(c_yes          IS NULL, 'Yes 1065', NULL),
    IF(c_no           IS NULL, 'No 1066', NULL));
  IF missing_concepts <> '' THEN
    SELECT CONCAT("Central Triage: concepts not found, their columns stay empty: ", missing_concepts) AS warning;
  END IF;

  SET c_sbp          = IFNULL(c_sbp, -1);
  SET c_dbp          = IFNULL(c_dbp, -1);
  SET c_rbs          = IFNULL(c_rbs, -1);
  SET c_known_htn    = IFNULL(c_known_htn, -1);
  SET c_dm_eligible  = IFNULL(c_dm_eligible, -1);
  SET c_was_referred = IFNULL(c_was_referred, -1);
  SET c_yes          = IFNULL(c_yes, -1);
  SET c_no           = IFNULL(c_no, -1);

  SET latest_obs = '(SELECT o.@col@ FROM obs o
      WHERE o.encounter_id = e.encounter_id AND o.voided = 0 AND o.concept_id = @c@
      ORDER BY o.obs_datetime DESC, o.obs_id DESC LIMIT 1)';
  SET latest_yes_no = CONCAT('CASE ', REPLACE(latest_obs, '@col@', 'value_coded'),
                             ' WHEN ', c_yes, ' THEN ''Yes'' WHEN ', c_no, ' THEN ''No'' END');

  -- Central Triage encounters to rebuild.
  DROP TEMPORARY TABLE IF EXISTS _ct_affected_encounters;
  CREATE TEMPORARY TABLE _ct_affected_encounters (encounter_id INT(11) PRIMARY KEY);

  IF last_sync IS NULL THEN
    INSERT INTO _ct_affected_encounters (encounter_id)
    SELECT e.encounter_id FROM encounter e WHERE e.form_id = c_form;
  ELSE
    INSERT IGNORE INTO _ct_affected_encounters (encounter_id)
    SELECT e.encounter_id FROM encounter e
    WHERE e.form_id = c_form
      AND (e.date_created >= last_sync OR e.date_changed >= last_sync OR e.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN obs o ON o.encounter_id = e.encounter_id
    WHERE e.form_id = c_form
      AND (o.date_created >= last_sync OR o.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN person p ON p.person_id = e.patient_id
    WHERE e.form_id = c_form
      AND (p.date_changed >= last_sync OR p.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN patient pt ON pt.patient_id = e.patient_id
    WHERE e.form_id = c_form
      AND (pt.date_changed >= last_sync OR pt.date_voided >= last_sync);
  END IF;

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_central_triage r ',
                  'INNER JOIN _ct_affected_encounters a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_central_triage (
    encounter_id, patient_id, uuid, visit_date, location_id, sex, dob,
    systolic_bp, diastolic_bp, rbs,
    known_hypertensive, dm_eligible, was_referred,
    date_created, date_last_modified, voided
  )
  SELECT
    e.encounter_id,
    e.patient_id,
    e.uuid,
    fn_local_date(e.encounter_datetime) AS visit_date,
    e.location_id,
    p.gender                            AS sex,
    p.birthdate                         AS dob,
    ', REPLACE(REPLACE(latest_obs, '@col@', 'value_numeric'), '@c@', c_sbp), ' AS systolic_bp,
    ', REPLACE(REPLACE(latest_obs, '@col@', 'value_numeric'), '@c@', c_dbp), ' AS diastolic_bp,
    ', REPLACE(REPLACE(latest_obs, '@col@', 'value_numeric'), '@c@', c_rbs), ' AS rbs,
    ', REPLACE(latest_yes_no, '@c@', c_known_htn),    ' AS known_hypertensive,
    ', REPLACE(latest_yes_no, '@c@', c_dm_eligible),  ' AS dm_eligible,
    ', REPLACE(latest_yes_no, '@c@', c_was_referred), ' AS was_referred,
    e.date_created,
    IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created,
       NULL, e.date_changed) AS date_last_modified,
    0 AS voided
  FROM encounter e
  INNER JOIN _ct_affected_encounters a ON a.encounter_id = e.encounter_id
  INNER JOIN patient pt ON pt.patient_id = e.patient_id AND pt.voided = 0
  INNER JOIN person p   ON p.person_id = e.patient_id AND p.voided = 0
  WHERE e.voided = 0
    AND e.form_id = ', c_form);
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _ct_affected_encounters;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_central_triage'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed Central Triage", CONCAT("Time: ", NOW());
END
