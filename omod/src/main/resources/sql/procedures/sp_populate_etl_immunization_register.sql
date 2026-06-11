CREATE PROCEDURE sp_populate_etl_immunization_register(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target tables are referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing immunization register", CONCAT("Time: ", NOW());

  -- The UI immunization form creates one encounter per dose with:
  --   concept 984  (IMMUNIZATIONS)      = coded vaccine type
  --   concept 1410 (VACCINATION DATE)   = date of vaccination
  --   concept 1418 (SEQUENCE NUMBER)    = dose number within series
  -- Register-column vaccines (concept IDs used in the pivot below):
  --   886    BCG
  --   783    OPV / Rota (sequence distinguishes 0..3 vs 5..6)
  --   781    DPT-HepB-Hib
  --   1423   PCV
  --   1422   IPV
  --   36, 159701  Measles
  -- Two places below must stay in sync if a vaccine is added: the inner
  -- HAVING vaccine_coded IN (...) filter and the per-column MAX(IF(...))
  -- pivot expressions.
  --
  -- The register row is per-patient, so on an incremental run we must
  -- recompute the full pivot for any patient whose immunization data has
  -- changed (editing a single dose otherwise produces a partial row).

  DROP TEMPORARY TABLE IF EXISTS _imm_affected_patients;
  CREATE TEMPORARY TABLE _imm_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _imm_affected_patients (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE o.concept_id IN (984, 1410, 1418)
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  -- Remove existing register rows for affected patients so the pivot below
  -- rebuilds them in full (avoids partial rows when a single dose is edited).
  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_immunization_register r ',
                  'INNER JOIN _imm_affected_patients a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- The pivot/INSERT is wrapped in dynamic SQL only to template the ETL target
  -- schema. Note literal single quotes inside are doubled ('') for CONCAT.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_immunization_register (
    patient_id, first_encounter_id, uuid, visit_date,
    infant_mrn, infant_name, dob, sex, mother_name, mother_mrn,
    woreda, kebele, house_no,
    bcg_date, opv_0, opv_1, opv_2, opv_3,
    dpt_hepb_hib_1, dpt_hepb_hib_2, dpt_hepb_hib_3,
    pcv_1, pcv_2, pcv_3, rota_1, rota_2, ipv,
    measles_1, measles_2, fully_immunized,
    date_created, date_last_modified, voided
  )
  SELECT
    agg.patient_id,
    agg.first_encounter_id,
    e.uuid,
    DATE(e.encounter_datetime)                                               AS visit_date,
    hid.identifier                                                           AS infant_mrn,
    TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name))     AS infant_name,
    p.birthdate                                                              AS dob,
    p.gender                                                                 AS sex,
    TRIM(CONCAT_WS('' '', mpn.given_name, mpn.middle_name, mpn.family_name))  AS mother_name,
    mhid.identifier                                                          AS mother_mrn,
    pa.address4                                                              AS woreda,
    pa.address5                                                              AS kebele,
    pa.address2                                                              AS house_no,
    agg.bcg_date,
    agg.opv_0, agg.opv_1, agg.opv_2, agg.opv_3,
    agg.dpt_hepb_hib_1, agg.dpt_hepb_hib_2, agg.dpt_hepb_hib_3,
    agg.pcv_1, agg.pcv_2, agg.pcv_3,
    agg.rota_1, agg.rota_2,
    agg.ipv,
    agg.measles_1, agg.measles_2,
    IF(agg.bcg_date IS NOT NULL
       AND agg.opv_0 IS NOT NULL AND agg.opv_1 IS NOT NULL AND agg.opv_2 IS NOT NULL AND agg.opv_3 IS NOT NULL
       AND agg.dpt_hepb_hib_1 IS NOT NULL AND agg.dpt_hepb_hib_2 IS NOT NULL AND agg.dpt_hepb_hib_3 IS NOT NULL
       AND agg.pcv_1 IS NOT NULL AND agg.pcv_2 IS NOT NULL AND agg.pcv_3 IS NOT NULL
       AND agg.measles_1 IS NOT NULL,
       ''Yes'', ''No'')                                                       AS fully_immunized,
    e.date_created,
    IF((e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created), NULL, e.date_changed) AS date_last_modified,
    0                                                                        AS voided
  FROM (
    SELECT
      patient_id,
      MIN(encounter_id)                                                       AS first_encounter_id,
      MAX(IF(vaccine_coded = 886  AND seq = 1, vax_date, NULL))               AS bcg_date,
      MAX(IF(vaccine_coded = 783  AND seq = 1, vax_date, NULL))               AS opv_0,
      MAX(IF(vaccine_coded = 783  AND seq = 2, vax_date, NULL))               AS opv_1,
      MAX(IF(vaccine_coded = 783  AND seq = 3, vax_date, NULL))               AS opv_2,
      MAX(IF(vaccine_coded = 783  AND seq = 4, vax_date, NULL))               AS opv_3,
      MAX(IF(vaccine_coded = 781  AND seq = 1, vax_date, NULL))               AS dpt_hepb_hib_1,
      MAX(IF(vaccine_coded = 781  AND seq = 2, vax_date, NULL))               AS dpt_hepb_hib_2,
      MAX(IF(vaccine_coded = 781  AND seq = 3, vax_date, NULL))               AS dpt_hepb_hib_3,
      MAX(IF(vaccine_coded = 1423 AND seq = 1, vax_date, NULL))               AS pcv_1,
      MAX(IF(vaccine_coded = 1423 AND seq = 2, vax_date, NULL))               AS pcv_2,
      MAX(IF(vaccine_coded = 1423 AND seq = 3, vax_date, NULL))               AS pcv_3,
      MAX(IF(vaccine_coded = 783  AND seq = 5, vax_date, NULL))               AS rota_1,
      MAX(IF(vaccine_coded = 783  AND seq = 6, vax_date, NULL))               AS rota_2,
      MAX(IF(vaccine_coded = 1422 AND seq = 1, vax_date, NULL))               AS ipv,
      MAX(IF(vaccine_coded IN (36, 159701) AND seq = 1, vax_date, NULL))      AS measles_1,
      MAX(IF(vaccine_coded IN (36, 159701) AND seq = 2, vax_date, NULL))      AS measles_2
    FROM (
      SELECT
        e.patient_id,
        e.encounter_id,
        MAX(IF(o.concept_id = 984,  o.value_coded,             NULL)) AS vaccine_coded,
        MAX(IF(o.concept_id = 1410, DATE(o.value_datetime),    NULL)) AS vax_date,
        MAX(IF(o.concept_id = 1418, o.value_numeric,           NULL)) AS seq
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      WHERE e.voided = 0
        AND o.concept_id IN (984, 1410, 1418)
        AND e.patient_id IN (SELECT patient_id FROM _imm_affected_patients)
      GROUP BY e.patient_id, e.encounter_id
      HAVING vaccine_coded IN (886, 783, 781, 1423, 1422, 36, 159701)
         AND vax_date IS NOT NULL
    ) doses
    GROUP BY patient_id
    HAVING bcg_date IS NOT NULL OR opv_0 IS NOT NULL OR opv_1 IS NOT NULL
        OR opv_2 IS NOT NULL OR opv_3 IS NOT NULL
        OR dpt_hepb_hib_1 IS NOT NULL OR dpt_hepb_hib_2 IS NOT NULL OR dpt_hepb_hib_3 IS NOT NULL
        OR pcv_1 IS NOT NULL OR pcv_2 IS NOT NULL OR pcv_3 IS NOT NULL
        OR rota_1 IS NOT NULL OR rota_2 IS NOT NULL OR ipv IS NOT NULL
        OR measles_1 IS NOT NULL OR measles_2 IS NOT NULL
  ) agg
  INNER JOIN encounter e   ON e.encounter_id = agg.first_encounter_id
  INNER JOIN person p      ON p.person_id = agg.patient_id AND p.voided = 0
  LEFT JOIN person_name pn ON pn.person_id = agg.patient_id AND pn.voided = 0 AND pn.preferred = 1
  LEFT JOIN patient_identifier hid
    ON hid.patient_id = agg.patient_id AND hid.voided = 0
    AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
  LEFT JOIN relationship rel
    ON rel.person_b = agg.patient_id AND rel.relationship = 3 AND rel.voided = 0
  LEFT JOIN person_name mpn
    ON mpn.person_id = rel.person_a AND mpn.voided = 0 AND mpn.preferred = 1
  LEFT JOIN patient_identifier mhid
    ON mhid.patient_id = rel.person_a AND mhid.voided = 0
    AND mhid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
  LEFT JOIN person_address pa
    ON pa.person_id = agg.patient_id AND pa.voided = 0 AND pa.preferred = 1');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _imm_affected_patients;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_immunization_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed immunization register", CONCAT("Time: ", NOW());
END
