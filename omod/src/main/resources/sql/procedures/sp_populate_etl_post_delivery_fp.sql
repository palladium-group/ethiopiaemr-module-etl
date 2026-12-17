CREATE PROCEDURE sp_populate_etl_post_delivery_fp(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_post_delivery_fp in the per-tenant ETL schema
  -- CONCAT(DATABASE(), '_etl') with one row per non-voided "Post Delivery
  -- Family Planning Checklist" (981ee726-…) encounter of a non-voided patient:
  --   * age: the patient's age in years on the visit date;
  --   * method_code: Which family planning method did the patient go home
  --     with? (a0b74ce5-…) as a code:
  --       OC    Combined Oral Contraceptive Pill
  --       INJ   Injections
  --       IMP   Implanon or Jadelle
  --       IUCD  Intrauterine Contraceptive Device (IUCD)
  --       TL    Tubectomy
  --       CON   Condoms
  --       NONE  Nothing
  -- An answer outside this list is written as NULL. When the question has
  -- more than one answer, the last one entered (highest obs_id) is used.
  --
  -- Rebuilds the encounters sp_etl_find_changed_encounters returns for
  -- last_sync; a full load (last_sync NULL) first empties the table.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_ppfp       INT;  -- Post Delivery Family Planning Checklist  981ee726-…
  DECLARE c_went_home  INT;  -- FP method the patient went home with   a0b74ce5-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing post delivery FP", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_ppfp FROM form WHERE uuid = '981ee726-d61d-4e85-b411-99e7682f75a4' LIMIT 1;

  IF f_ppfp IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_post_delivery_fp', 'skipped', 'the Post Delivery Family Planning Checklist form (981ee726-…) is not in the form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_went_home FROM concept WHERE uuid = 'a0b74ce5-e6f7-48a9-9120-85960718293a' LIMIT 1;
  SET c_went_home = IFNULL(c_went_home, -1);

  -- answer concept -> method code
  DROP TEMPORARY TABLE IF EXISTS _ppfp_code;
  CREATE TEMPORARY TABLE _ppfp_code (
    answer_id   INT(11)     NOT NULL PRIMARY KEY,
    code        VARCHAR(10) NOT NULL);
  INSERT IGNORE INTO _ppfp_code
  SELECT concept_id, m.code FROM concept
  INNER JOIN (
    SELECT '780AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' AS uuid, 'OC' AS code UNION ALL
    SELECT '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'INJ' UNION ALL
    SELECT '7729b519-63d1-4f26-9fb7-5333c4e8970c', 'IMP' UNION ALL
    SELECT '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IMP' UNION ALL
    SELECT '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IUCD' UNION ALL
    SELECT '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'TL' UNION ALL
    SELECT '190AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'CON' UNION ALL
    SELECT '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'NONE'
  ) m ON m.uuid = concept.uuid;

  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT IGNORE INTO _etl_forms (form_id) VALUES (f_ppfp);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_post_delivery_fp');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_post_delivery_fp r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_post_delivery_fp (
    encounter_id, patient_id, uuid, visit_date, age, method_code,
    date_created, date_last_modified, voided
  )
  SELECT e.encounter_id, e.patient_id, e.uuid, fn_local_date(e.encounter_datetime),
         TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(e.encounter_datetime)),
         SUBSTRING_INDEX(GROUP_CONCAT(k.code ORDER BY o.obs_id), '','', -1),
         e.date_created,
         IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed),
         0
  FROM _etl_changed_enc a
  INNER JOIN encounter e ON e.encounter_id = a.encounter_id AND e.voided = 0 AND e.form_id = ', f_ppfp, '
  INNER JOIN patient pt  ON pt.patient_id = e.patient_id AND pt.voided = 0
  INNER JOIN person p    ON p.person_id = e.patient_id AND p.voided = 0
  LEFT JOIN obs o        ON o.encounter_id = e.encounter_id AND o.voided = 0
                        AND o.concept_id = ', c_went_home, '
  LEFT JOIN _ppfp_code k ON k.answer_id = o.value_coded
  GROUP BY e.encounter_id');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _ppfp_code;
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_post_delivery_fp'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed post delivery FP", CONCAT("Time: ", NOW());
END
