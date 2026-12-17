CREATE PROCEDURE sp_populate_etl_death_note(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_death_note in the per-tenant ETL schema CONCAT(DATABASE(), '_etl')
  -- with one row per non-voided "Death Note" (d0a1b2c3-…) encounter of a
  -- non-voided patient:
  --   * death_date: the local date of Date and Time of Death (293a415b-…),
  --     else of Pronounced Death date and time (d0b1c2d3-…), else the
  --     encounter date; death_date_source says which: DEATH, PRONOUNCED or
  --     ENCOUNTER;
  --   * place_of_death: Place of Death (be5ceb9f-…) as a code: ED (Emergency
  --     Department), ICU, WARD, OR (Operating Room), HOME, ARRIVAL (On
  --     Arrival) or OTHER;
  --   * pregnancy_related: Is this a pregnancy-related death (a7b9201b-…) as
  --     YES or NO;
  --   * pregnancy_timing: Timing of death relative to pregnancy (47999088-…)
  --     as PREGNANT, 42D (within 42 days of termination or delivery) or 1Y
  --     (43 days to 1 year after).
  -- An answer outside these lists is written as NULL. When a question has
  -- more than one answer, the last one entered (highest obs_id) is used.
  --
  -- A patient with more than one Death Note has more than one row.
  --
  -- Rebuilds the encounters sp_etl_find_changed_encounters returns for
  -- last_sync; a full load (last_sync NULL) first empties the table.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_death       INT;  -- Death Note                           d0a1b2c3-…
  DECLARE c_death_dt    INT;  -- Date and Time of Death               293a415b-…
  DECLARE c_pronounced  INT;  -- Pronounced Death date and time       d0b1c2d3-…
  DECLARE c_place       INT;  -- Place of Death                       be5ceb9f-…
  DECLARE c_preg        INT;  -- Is this a pregnancy-related death    a7b9201b-…
  DECLARE c_timing      INT;  -- Timing of death relative to pregnancy 47999088-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing death notes", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_death FROM form WHERE uuid = 'd0a1b2c3-4d5e-6789-8abc-def012345678' LIMIT 1;

  IF f_death IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_death_note', 'skipped', 'the Death Note form (d0a1b2c3-…) is not in the form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_death_dt   FROM concept WHERE uuid = '293a415b-3647-5678-9012-345678abcd09' LIMIT 1;
  SELECT concept_id INTO c_pronounced FROM concept WHERE uuid = 'd0b1c2d3-4e5f-6789-8abc-def012345679' LIMIT 1;
  SELECT concept_id INTO c_place      FROM concept WHERE uuid = 'be5ceb9f-0de5-483c-8e22-1d98b792c3ce' LIMIT 1;
  SELECT concept_id INTO c_preg       FROM concept WHERE uuid = 'a7b9201b-be22-4381-a054-28e05b9154a6' LIMIT 1;
  SELECT concept_id INTO c_timing     FROM concept WHERE uuid = '47999088-dff1-4515-a47f-78cadd67b843' LIMIT 1;
  SET c_death_dt   = IFNULL(c_death_dt, -1);
  SET c_pronounced = IFNULL(c_pronounced, -1);
  SET c_place      = IFNULL(c_place, -1);
  SET c_preg       = IFNULL(c_preg, -1);
  SET c_timing     = IFNULL(c_timing, -1);

  -- (question concept, answer concept) -> code
  DROP TEMPORARY TABLE IF EXISTS _death_code;
  CREATE TEMPORARY TABLE _death_code (
    question_id INT(11)     NOT NULL,
    answer_id   INT(11)     NOT NULL,
    code        VARCHAR(10) NOT NULL,
    PRIMARY KEY (question_id, answer_id));
  INSERT IGNORE INTO _death_code
  SELECT c_place, concept_id, m.code FROM concept
  INNER JOIN (
    SELECT '160473AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' AS uuid, 'ED' AS code UNION ALL
    SELECT '42c16460-5230-43a7-9465-3fe91e2e75a2', 'ICU' UNION ALL
    SELECT 'ee7ce4a6-1bc2-401c-b2cd-6e51c5de3370', 'WARD' UNION ALL
    SELECT '164834AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OR' UNION ALL
    SELECT '1536AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'HOME' UNION ALL
    SELECT '159626AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'ARRIVAL' UNION ALL
    SELECT '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTHER'
  ) m ON m.uuid = concept.uuid;
  INSERT IGNORE INTO _death_code
  SELECT c_timing, concept_id, m.code FROM concept
  INNER JOIN (
    SELECT '418cd335-fa92-4879-a37f-b0cb13a5812c' AS uuid, 'PREGNANT' AS code UNION ALL
    SELECT '36afa955-dc48-4862-954c-39fb6d5515d2', '42D' UNION ALL
    SELECT 'f9162585-85ef-4668-ab6e-cf9e2cac8f49', '1Y'
  ) m ON m.uuid = concept.uuid;
  INSERT IGNORE INTO _death_code
  SELECT c_preg, concept_id, m.code FROM concept
  INNER JOIN (
    SELECT '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' AS uuid, 'YES' AS code UNION ALL
    SELECT '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'NO'
  ) m ON m.uuid = concept.uuid;

  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT IGNORE INTO _etl_forms (form_id) VALUES (f_death);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_death_note');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_death_note r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_death_note (
    encounter_id, patient_id, uuid, visit_date, death_date, death_date_source,
    place_of_death, pregnancy_related, pregnancy_timing, date_created, date_last_modified, voided
  )
  SELECT x.encounter_id, x.patient_id, x.uuid, x.visit_date,
         COALESCE(fn_local_date(x.death_dt), fn_local_date(x.pronounced_dt), x.visit_date),
         CASE WHEN x.death_dt IS NOT NULL THEN ''DEATH''
              WHEN x.pronounced_dt IS NOT NULL THEN ''PRONOUNCED''
              ELSE ''ENCOUNTER'' END,
         x.place_of_death, x.pregnancy_related, x.pregnancy_timing,
         x.date_created, x.date_last_modified, 0
  FROM (
  SELECT e.encounter_id, e.patient_id, e.uuid, fn_local_date(e.encounter_datetime) AS visit_date,
         CAST(SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_death_dt, ', o.value_datetime, NULL) ORDER BY o.obs_id), '','', -1) AS DATETIME) AS death_dt,
         CAST(SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_pronounced, ', o.value_datetime, NULL) ORDER BY o.obs_id), '','', -1) AS DATETIME) AS pronounced_dt,
         SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_place, ', k.code, NULL) ORDER BY o.obs_id), '','', -1) AS place_of_death,
         SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_preg, ', k.code, NULL) ORDER BY o.obs_id), '','', -1) AS pregnancy_related,
         SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_timing, ', k.code, NULL) ORDER BY o.obs_id), '','', -1) AS pregnancy_timing,
         e.date_created,
         IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified
  FROM _etl_changed_enc a
  INNER JOIN encounter e ON e.encounter_id = a.encounter_id AND e.voided = 0 AND e.form_id = ', f_death, '
  INNER JOIN patient pt  ON pt.patient_id = e.patient_id AND pt.voided = 0
  INNER JOIN person p    ON p.person_id = e.patient_id AND p.voided = 0
  LEFT JOIN obs o        ON o.encounter_id = e.encounter_id AND o.voided = 0
                        AND o.concept_id IN (', c_death_dt, ', ', c_pronounced, ', ', c_place, ', ', c_preg, ', ', c_timing, ')
  LEFT JOIN _death_code k ON k.question_id = o.concept_id AND k.answer_id = o.value_coded
  GROUP BY e.encounter_id) x');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _death_code;
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_death_note'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed death notes", CONCAT("Time: ", NOW());
END
