CREATE PROCEDURE sp_populate_etl_post_abortion_fp(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_post_abortion_fp in the per-tenant ETL schema
  -- CONCAT(DATABASE(), '_etl') with one row per non-voided encounter of a
  -- non-voided patient that recorded a family planning method of a known
  -- category after an abortion:
  --   * "Safe Abortion" form (1e55759a-…): Accepted Family Planning methods
  --     (3b96324b-…) or Post abortion contraceptive method provided (d104e207-…);
  --   * "Family Planning" form (8357cfb2-…): Family Planning Method Provided
  --     (3b96324b-…), when Type of Abortion (160850), Type of Evacuation
  --     (38e93ecf-…) or Post abortion contraception (6539bae9-…) is filled.
  --
  -- method_codes lists the categories of the methods given, by answer (as the
  -- MCH indicator definitions group them):
  --   OC   Pills, Oral contraceptive; OC-Oral Contraceptive (FP form)
  --   INJ  Depo-Provera, Injectable; Inj-Injectable (FP form)
  --   IMP  Implant; Imp-Implanon (FP form)
  --   IUCD Intra Uterine Contraceptive Device, IUCD
  --   TL   Female sterilization; TL-Tubal Ligation (FP form)
  --   VAS  Male sterilization; V-Vasectomy (FP form)
  --   OTH  Condoms, male / female condom, emergency contraceptive; on the FP
  --        form also Norplant (Sinoplant), Jadelle, Diaphragm and Other
  -- An answer outside these lists gives no category.
  --
  -- Rebuilds the encounters sp_etl_find_changed_encounters returns for
  -- last_sync; a full load (last_sync NULL) first empties the table.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_safe_abortion INT;  -- Safe Abortion form   1e55759a-…
  DECLARE f_fp            INT;  -- Family Planning form 8357cfb2-…
  DECLARE c_fp_method     INT;  -- Family planning method        3b96324b-…
  DECLARE c_pac_method    INT;  -- Post abortion contraceptive   d104e207-…
  DECLARE c_abortion_type INT;  -- Type of Abortion              160850
  DECLARE c_evacuation    INT;  -- Type of Evacuation            38e93ecf-…
  DECLARE c_pac_text      INT;  -- Post abortion contraception   6539bae9-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing post abortion family planning", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_safe_abortion FROM form WHERE uuid = '1e55759a-04ca-4c6f-9d26-d7fbf1497e34' LIMIT 1;
  SELECT form_id INTO f_fp            FROM form WHERE uuid = '8357cfb2-5c21-4550-8958-21b487ae9e52' LIMIT 1;

  IF f_safe_abortion IS NULL AND f_fp IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_post_abortion_fp', 'skipped', 'neither the Safe Abortion (1e55759a-…) nor the Family Planning (8357cfb2-…) form is in the form table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO c_fp_method     FROM concept WHERE uuid = '3b96324b-c6e9-4361-9709-9f7f25f7c131' LIMIT 1;
  SELECT concept_id INTO c_pac_method    FROM concept WHERE uuid = 'd104e207-545e-4895-8130-f00d361fb3e8' LIMIT 1;
  SELECT concept_id INTO c_abortion_type FROM concept WHERE uuid = '160850AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_evacuation    FROM concept WHERE uuid = '38e93ecf-2867-487a-8778-b0429fce9d17' LIMIT 1;
  SELECT concept_id INTO c_pac_text      FROM concept WHERE uuid = '6539bae9-75b1-4853-b2f6-8ea19650c8e8' LIMIT 1;
  SET f_safe_abortion = IFNULL(f_safe_abortion, -1);
  SET f_fp            = IFNULL(f_fp, -1);
  SET c_fp_method     = IFNULL(c_fp_method, -1);
  SET c_pac_method    = IFNULL(c_pac_method, -1);
  SET c_abortion_type = IFNULL(c_abortion_type, -1);
  SET c_evacuation    = IFNULL(c_evacuation, -1);
  SET c_pac_text      = IFNULL(c_pac_text, -1);

  -- (form, answer concept) -> method category
  DROP TEMPORARY TABLE IF EXISTS _pafp_category;
  CREATE TEMPORARY TABLE _pafp_category (
    form_id    INT(11)     NOT NULL,
    concept_id INT(11)     NOT NULL,
    category   VARCHAR(10) NOT NULL,
    PRIMARY KEY (form_id, concept_id));
  INSERT IGNORE INTO _pafp_category
  SELECT f_safe_abortion, concept_id, m.category FROM concept
  INNER JOIN (
    SELECT '780AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' AS uuid, 'OC' AS category UNION ALL
    SELECT '159783AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OC' UNION ALL
    SELECT '5537975e-ce76-4306-8d58-764e240babdd', 'INJ' UNION ALL
    SELECT '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'INJ' UNION ALL
    SELECT '301b1b09-d886-4857-a695-a1ae0b811188', 'INJ' UNION ALL
    SELECT '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IMP' UNION ALL
    SELECT '159589AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IMP' UNION ALL
    SELECT '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IUCD' UNION ALL
    SELECT '5276AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'TL' UNION ALL
    SELECT '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'TL' UNION ALL
    SELECT '1489AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'VAS' UNION ALL
    SELECT '190AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '160570AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH'
  ) m ON m.uuid = concept.uuid;
  INSERT IGNORE INTO _pafp_category
  SELECT f_fp, concept_id, m.category FROM concept
  INNER JOIN (
    SELECT '3b8e5288-63bb-4901-85fd-ba164f9e8c32' AS uuid, 'OC' AS category UNION ALL
    SELECT 'ba1f92b1-741a-49a0-bf35-57d66a5194b3', 'INJ' UNION ALL
    SELECT '7729b519-63d1-4f26-9fb7-5333c4e8970c', 'IMP' UNION ALL
    SELECT '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'IUCD' UNION ALL
    SELECT '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'TL' UNION ALL
    SELECT '1489AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'VAS' UNION ALL
    SELECT '164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT 'ea3322bf-6644-40e0-a22e-04e2c2c7a128', 'OTH' UNION ALL
    SELECT '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '5278AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH' UNION ALL
    SELECT '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', 'OTH'
  ) m ON m.uuid = concept.uuid;

  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT IGNORE INTO _etl_forms (form_id) VALUES (f_safe_abortion), (f_fp);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  -- Family Planning encounters with an abortion field filled.
  DROP TEMPORARY TABLE IF EXISTS _pafp_fp_abortion;
  CREATE TEMPORARY TABLE _pafp_fp_abortion (encounter_id INT(11) PRIMARY KEY);
  INSERT IGNORE INTO _pafp_fp_abortion (encounter_id)
  SELECT DISTINCT o.encounter_id
  FROM _etl_changed_enc a
  INNER JOIN encounter e ON e.encounter_id = a.encounter_id AND e.form_id = f_fp
  INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
  WHERE o.concept_id IN (c_abortion_type, c_evacuation, c_pac_text);

  -- The method categories of each changed encounter that has any.
  DROP TEMPORARY TABLE IF EXISTS _pafp_rows;
  CREATE TEMPORARY TABLE _pafp_rows (
    encounter_id INT(11) PRIMARY KEY,
    method_codes VARCHAR(100));
  INSERT INTO _pafp_rows (encounter_id, method_codes)
  SELECT e.encounter_id,
         CONCAT_WS(',',
           IF(MAX(k.category = 'OC'),   'OC',   NULL),
           IF(MAX(k.category = 'INJ'),  'INJ',  NULL),
           IF(MAX(k.category = 'IMP'),  'IMP',  NULL),
           IF(MAX(k.category = 'IUCD'), 'IUCD', NULL),
           IF(MAX(k.category = 'TL'),   'TL',   NULL),
           IF(MAX(k.category = 'VAS'),  'VAS',  NULL),
           IF(MAX(k.category = 'OTH'),  'OTH',  NULL))
  FROM _etl_changed_enc a
  INNER JOIN encounter e ON e.encounter_id = a.encounter_id AND e.voided = 0
  INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
  INNER JOIN _pafp_category k ON k.form_id = e.form_id AND k.concept_id = o.value_coded
  LEFT JOIN _pafp_fp_abortion fa ON fa.encounter_id = e.encounter_id
  WHERE (e.form_id = f_safe_abortion AND o.concept_id IN (c_fp_method, c_pac_method))
     OR (e.form_id = f_fp AND o.concept_id = c_fp_method AND fa.encounter_id IS NOT NULL)
  GROUP BY e.encounter_id;

  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_post_abortion_fp');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_post_abortion_fp r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_post_abortion_fp (
    encounter_id, patient_id, uuid, visit_date, source_form, method_codes,
    date_created, date_last_modified, voided
  )
  SELECT e.encounter_id, e.patient_id, e.uuid, fn_local_date(e.encounter_datetime),
         IF(e.form_id = ', f_safe_abortion, ', ''Safe Abortion'', ''Family Planning''),
         r.method_codes,
         e.date_created,
         IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed),
         0
  FROM _pafp_rows r
  INNER JOIN encounter e ON e.encounter_id = r.encounter_id AND e.voided = 0
  INNER JOIN patient pt  ON pt.patient_id = e.patient_id AND pt.voided = 0
  INNER JOIN person p    ON p.person_id = e.patient_id AND p.voided = 0');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _pafp_rows;
  DROP TEMPORARY TABLE IF EXISTS _pafp_fp_abortion;
  DROP TEMPORARY TABLE IF EXISTS _pafp_category;
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_post_abortion_fp'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed post abortion family planning", CONCAT("Time: ", NOW());
END
