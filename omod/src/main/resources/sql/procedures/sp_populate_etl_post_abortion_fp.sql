CREATE PROCEDURE sp_populate_etl_post_abortion_fp(IN last_sync DATETIME)
proc: BEGIN
  -- Fills etl_post_abortion_fp in the per-tenant ETL schema
  -- CONCAT(DATABASE(), '_etl') with one row per non-voided encounter of a
  -- non-voided patient that recorded a family planning method after an
  -- abortion:
  --   * "Safe Abortion" form (1e55759a-…): Accepted Family Planning methods
  --     (3b96324b-…) or Post abortion contraceptive method provided (d104e207-…);
  --   * "Family Planning" form (8357cfb2-…): Family Planning Method Provided
  --     (3b96324b-…), when Type of Abortion (160850), Type of Evacuation
  --     (38e93ecf-…) or Post abortion contraception (6539bae9-…) is filled.
  --
  -- method_codes lists the categories of the methods given, by answer:
  --   OC   Pills, Oral contraceptive; OC-Oral Contraceptive (FP form)
  --   INJ  Depo-Provera, Injectable; Inj-Injectable (FP form)
  --   IMP  Implant; Imp-Implanon (FP form)
  --   IUCD Intra Uterine Contraceptive Device, IUCD
  --   TL   Female sterilization; TL-Tubal Ligation (FP form)
  --   VAS  Male sterilization; V-Vasectomy (FP form)
  --   OTH  Condoms, male / female condom, emergency contraceptive; on the FP
  --        form also Norplant, Jadelle, Diaphragm and Other
  --
  -- Rebuilds every encounter of the two forms whose encounter, obs, person or
  -- patient changed since last_sync (all of them when last_sync is NULL).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_safe_abortion INT;  -- Safe Abortion form   1e55759a-…
  DECLARE f_fp            INT;  -- Family Planning form 8357cfb2-…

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
  SET f_safe_abortion = IFNULL(f_safe_abortion, -1);
  SET f_fp = IFNULL(f_fp, -1);

  DROP TEMPORARY TABLE IF EXISTS _pafp_affected_enc;
  CREATE TEMPORARY TABLE _pafp_affected_enc (encounter_id INT(11) PRIMARY KEY);

  IF last_sync IS NULL THEN
    INSERT INTO _pafp_affected_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e WHERE e.form_id IN (f_safe_abortion, f_fp);
  ELSE
    INSERT IGNORE INTO _pafp_affected_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e
    WHERE e.form_id IN (f_safe_abortion, f_fp)
      AND (e.date_created >= last_sync OR e.date_changed >= last_sync OR e.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN obs o ON o.encounter_id = e.encounter_id
    WHERE e.form_id IN (f_safe_abortion, f_fp)
      AND (o.date_created >= last_sync OR o.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN person p ON p.person_id = e.patient_id
    WHERE e.form_id IN (f_safe_abortion, f_fp)
      AND (p.date_changed >= last_sync OR p.date_voided >= last_sync)
    UNION
    SELECT e.encounter_id FROM encounter e
    INNER JOIN patient pt ON pt.patient_id = e.patient_id
    WHERE e.form_id IN (f_safe_abortion, f_fp)
      AND (pt.date_changed >= last_sync OR pt.date_voided >= last_sync);
  END IF;

  -- The method categories of each affected encounter.
  DROP TEMPORARY TABLE IF EXISTS _pafp_rows;
  CREATE TEMPORARY TABLE _pafp_rows (
    encounter_id INT(11) PRIMARY KEY,
    method_codes VARCHAR(100));

  INSERT INTO _pafp_rows (encounter_id, method_codes)
  SELECT m.encounter_id,
         CONCAT_WS(',',
           IF(MAX(m.category = 'OC'),   'OC',   NULL),
           IF(MAX(m.category = 'INJ'),  'INJ',  NULL),
           IF(MAX(m.category = 'IMP'),  'IMP',  NULL),
           IF(MAX(m.category = 'IUCD'), 'IUCD', NULL),
           IF(MAX(m.category = 'TL'),   'TL',   NULL),
           IF(MAX(m.category = 'VAS'),  'VAS',  NULL),
           IF(MAX(m.category = 'OTH'),  'OTH',  NULL))
  FROM (
    SELECT e.encounter_id,
           CASE
             WHEN e.form_id = f_safe_abortion THEN
               CASE
                 WHEN ac.uuid IN ('780AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '159783AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'OC'
                 WHEN ac.uuid IN ('5537975e-ce76-4306-8d58-764e240babdd', '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                  '301b1b09-d886-4857-a695-a1ae0b811188') THEN 'INJ'
                 WHEN ac.uuid IN ('1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '159589AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'IMP'
                 WHEN ac.uuid = '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'IUCD'
                 WHEN ac.uuid IN ('5276AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'TL'
                 WHEN ac.uuid = '1489AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'VAS'
                 WHEN ac.uuid IN ('190AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                  '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '160570AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'OTH'
               END
             ELSE
               CASE
                 WHEN ac.uuid = '3b8e5288-63bb-4901-85fd-ba164f9e8c32' THEN 'OC'
                 WHEN ac.uuid = 'ba1f92b1-741a-49a0-bf35-57d66a5194b3' THEN 'INJ'
                 WHEN ac.uuid = '7729b519-63d1-4f26-9fb7-5333c4e8970c' THEN 'IMP'
                 WHEN ac.uuid = '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'IUCD'
                 WHEN ac.uuid = '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'TL'
                 WHEN ac.uuid = '1489AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'VAS'
                 WHEN ac.uuid IN ('164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                  'ea3322bf-6644-40e0-a22e-04e2c2c7a128', '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                  '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '5278AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                  '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'OTH'
               END
           END AS category
    FROM encounter e
    INNER JOIN _pafp_affected_enc a ON a.encounter_id = e.encounter_id
    INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    INNER JOIN concept q ON q.concept_id = o.concept_id
    INNER JOIN concept ac ON ac.concept_id = o.value_coded
    WHERE e.voided = 0
      AND ((e.form_id = f_safe_abortion
            AND q.uuid IN ('3b96324b-c6e9-4361-9709-9f7f25f7c131', 'd104e207-545e-4895-8130-f00d361fb3e8'))
        OR (e.form_id = f_fp
            AND q.uuid = '3b96324b-c6e9-4361-9709-9f7f25f7c131'
            AND EXISTS (SELECT 1 FROM obs ab
                        INNER JOIN concept abq ON abq.concept_id = ab.concept_id
                        WHERE ab.encounter_id = e.encounter_id AND ab.voided = 0
                          AND abq.uuid IN ('160850AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
                                           '38e93ecf-2867-487a-8778-b0429fce9d17',
                                           '6539bae9-75b1-4853-b2f6-8ea19650c8e8'))))
  ) m
  GROUP BY m.encounter_id;

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_post_abortion_fp r ',
                  'INNER JOIN _pafp_affected_enc a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_post_abortion_fp (
    encounter_id, patient_id, uuid, visit_date, source_form, method_codes,
    date_created, date_last_modified, voided
  )
  SELECT e.encounter_id, e.patient_id, e.uuid, fn_local_date(e.encounter_datetime),
         IF(e.form_id = ', f_safe_abortion, ', ''Safe Abortion'', ''Family Planning''),
         NULLIF(r.method_codes, ''''),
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
  DROP TEMPORARY TABLE IF EXISTS _pafp_affected_enc;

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
