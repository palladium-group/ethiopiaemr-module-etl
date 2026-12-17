CREATE PROCEDURE sp_populate_etl_pnc_followup(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_pnc_followup in the per-tenant ETL schema CONCAT(DATABASE(), '_etl')
  -- with one row per non-voided "Post Natal Follow Up Sheet" (3c85e7b0-…)
  -- encounter of a non-voided patient:
  --   * visit_period: Visit time (period) (92cdbe51-…) as a code:
  --       0-24H   0 to 24 hours
  --       24H     24 hours (mothers who stay 24 hours after delivery)
  --       25-48H  25 to 48 hours
  --       49-72H  49 to 72 hours
  --       73H-7D  73 hours to 7 days
  --       8-42D   8 to 42 days
  --   * place_of_delivery: Place of delivery (95c1a421-…) as SF (same
  --     facility), OF (other facility) or HOME;
  --   * pph: 1 when Maternal complication (b8d2d2e4-…) has Postpartum
  --     hemorrhage (PPH), else 0.
  -- An answer outside these lists is written as NULL. When a question has
  -- more than one answer, the last one entered (highest obs_id) is used.
  --
  -- Rebuilds the encounters sp_etl_find_changed_encounters returns for
  -- last_sync; a full load (last_sync NULL) first empties the table.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_pnc        INT;  -- Post Natal Follow Up Sheet  3c85e7b0-…
  DECLARE c_period     INT;  -- Visit time (period)         92cdbe51-…
  DECLARE c_place      INT;  -- Place of delivery           95c1a421-…
  DECLARE c_complic    INT;  -- Maternal complication       b8d2d2e4-…
  DECLARE a_pph        INT;  -- Postpartum hemorrhage (PPH) 275bbf5f-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing PNC follow-up", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_pnc FROM form WHERE uuid = '3c85e7b0-1f2d-5f9c-9f49-e2552b0ffc8b' LIMIT 1;

  IF f_pnc IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_pnc_followup', 'skipped', 'the Post Natal Follow Up Sheet form (3c85e7b0-…) is not in the form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_period  FROM concept WHERE uuid = '92cdbe51-cf45-44f6-b8fd-7af3b164b327' LIMIT 1;
  SELECT concept_id INTO c_place   FROM concept WHERE uuid = '95c1a421-bf82-5ecf-89cb-9b1bd9f46fa0' LIMIT 1;
  SELECT concept_id INTO c_complic FROM concept WHERE uuid = 'b8d2d2e4-ca50-4b07-a305-9471fd032420' LIMIT 1;
  SELECT concept_id INTO a_pph     FROM concept WHERE uuid = '275bbf5f-a454-4298-b17e-1adc52b65980' LIMIT 1;
  SET c_period  = IFNULL(c_period, -1);
  SET c_place   = IFNULL(c_place, -1);
  SET c_complic = IFNULL(c_complic, -1);
  SET a_pph     = IFNULL(a_pph, -1);

  -- (question concept, answer concept) -> code
  DROP TEMPORARY TABLE IF EXISTS _pnc_code;
  CREATE TEMPORARY TABLE _pnc_code (
    question_id INT(11)     NOT NULL,
    answer_id   INT(11)     NOT NULL,
    code        VARCHAR(10) NOT NULL,
    PRIMARY KEY (question_id, answer_id));
  INSERT IGNORE INTO _pnc_code
  SELECT c_period, concept_id, m.code FROM concept
  INNER JOIN (
    SELECT 'e2e65fef-af7b-528e-a88f-56e04317b963' AS uuid, '0-24H' AS code UNION ALL
    SELECT 'f0f1dfc1-bd0f-4f9a-8652-6ee2c6946636', '24H' UNION ALL
    SELECT '25006c7a-4043-5642-b3a7-be7d1d37e44f', '25-48H' UNION ALL
    SELECT '7940f146-0e01-4fe4-9da9-744f5e02e73f', '49-72H' UNION ALL
    SELECT '40aa3532-c0c3-5cb5-a086-7368c7e996de', '73H-7D' UNION ALL
    SELECT '17769727-3627-5b30-b562-2a3d4506af7a', '8-42D'
  ) m ON m.uuid = concept.uuid;
  INSERT IGNORE INTO _pnc_code
  SELECT c_place, concept_id, m.code FROM concept
  INNER JOIN (
    SELECT '163266AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' AS uuid, 'SF' AS code UNION ALL
    SELECT '2a935d2a-a61f-4dae-aec8-3b8b8a0d3da1', 'OF' UNION ALL
    SELECT '1536AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'HOME'
  ) m ON m.uuid = concept.uuid;

  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT IGNORE INTO _etl_forms (form_id) VALUES (f_pnc);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_pnc_followup');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_pnc_followup r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_pnc_followup (
    encounter_id, patient_id, uuid, visit_date, visit_period, place_of_delivery, pph,
    date_created, date_last_modified, voided
  )
  SELECT e.encounter_id, e.patient_id, e.uuid, fn_local_date(e.encounter_datetime),
         SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_period, ', k.code, NULL) ORDER BY o.obs_id), '','', -1),
         SUBSTRING_INDEX(GROUP_CONCAT(IF(o.concept_id = ', c_place, ', k.code, NULL) ORDER BY o.obs_id), '','', -1),
         IF(MAX(o.concept_id = ', c_complic, ' AND o.value_coded = ', a_pph, ') = 1, 1, 0),
         e.date_created,
         IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed),
         0
  FROM _etl_changed_enc a
  INNER JOIN encounter e ON e.encounter_id = a.encounter_id AND e.voided = 0 AND e.form_id = ', f_pnc, '
  INNER JOIN patient pt  ON pt.patient_id = e.patient_id AND pt.voided = 0
  INNER JOIN person p    ON p.person_id = e.patient_id AND p.voided = 0
  LEFT JOIN obs o        ON o.encounter_id = e.encounter_id AND o.voided = 0
                        AND o.concept_id IN (', c_period, ', ', c_place, ', ', c_complic, ')
  LEFT JOIN _pnc_code k  ON k.question_id = o.concept_id AND k.answer_id = o.value_coded
  GROUP BY e.encounter_id');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _pnc_code;
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_pnc_followup'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed PNC follow-up", CONCAT("Time: ", NOW());
END
