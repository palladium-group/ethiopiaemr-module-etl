CREATE PROCEDURE sp_populate_etl_program_discontinuation(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing Program Discontinuation data", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_patient_program_discontinuation (
    patient_id, uuid, visit_id, visit_date, program_uuid, program_name,
    encounter_id, discontinuation_reason, effective_discontinuation_date,
    trf_out_verified, trf_out_verification_date, date_died,
    transfer_facility, transfer_date, death_reason, specific_death_cause,
    natural_causes, non_natural_cause, date_created, date_last_modified
  )
  SELECT
    e.patient_id, e.uuid, e.visit_id, e.encounter_datetime,
    et.uuid AS program_uuid,
    CASE et.uuid
      WHEN '2bdada65-4c72-4a48-8730-859890e25cee' THEN 'HIV'
      WHEN 'd3e3d723-7458-4b4e-8998-408e8a551a84' THEN 'TB'
      WHEN 'bb77c683-2144-48a5-a011-66d904d776c9' THEN 'TPT'
      ELSE et.name
    END AS program_name,
    e.encounter_id,
    COALESCE(MAX(IF(o.concept_id = 161555, o.value_coded, NULL)), MAX(IF(o.concept_id = 159786, o.value_coded, NULL))) AS discontinuation_reason,
    COALESCE(MAX(IF(o.concept_id = 164384, o.value_datetime, NULL)), MAX(IF(o.concept_id = 159787, o.value_datetime, NULL))) AS effective_discontinuation_date,
    MAX(IF(o.concept_id = 1285, o.value_coded, NULL)) AS trf_out_verified,
    MAX(IF(o.concept_id = 164133, o.value_datetime, NULL)) AS trf_out_verification_date,
    MAX(IF(o.concept_id = 1543, o.value_datetime, NULL)) AS date_died,
    MAX(IF(o.concept_id = 159495, LEFT(TRIM(o.value_text), 100), NULL)) AS transfer_facility,
    MAX(IF(o.concept_id = 160649, o.value_datetime, NULL)) AS transfer_date,
    MAX(IF(o.concept_id = 1599, o.value_coded, NULL)) AS death_reason,
    MAX(IF(o.concept_id = 1748, o.value_coded, NULL)) AS specific_death_cause,
    MAX(IF(o.concept_id = 162580, LEFT(TRIM(o.value_text), 200), NULL)) AS natural_causes,
    MAX(IF(o.concept_id = 160218, LEFT(TRIM(o.value_text), 200), NULL)) AS non_natural_cause,
    e.date_created,
    IF(MAX(o.date_created) > MIN(e.date_created), MAX(o.date_created), NULL) AS date_last_modified
  FROM openmrs.encounter e
  INNER JOIN openmrs.person p ON p.person_id = e.patient_id AND p.voided = 0
  INNER JOIN openmrs.obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    AND o.concept_id IN (161555, 159786, 159787, 164384, 1543, 159495, 160649, 1285, 164133, 1599, 1748, 162580, 160218)
  INNER JOIN openmrs.encounter_type et ON et.encounter_type_id = e.encounter_type
    AND et.uuid IN (
      '2bdada65-4c72-4a48-8730-859890e25cee',
      'd3e3d723-7458-4b4e-8998-408e8a551a84',
      'bb77c683-2144-48a5-a011-66d904d776c9'
    )
  WHERE e.voided = 0
    AND (last_sync IS NULL OR e.date_created >= last_sync OR e.date_changed >= last_sync)
  GROUP BY e.encounter_id
  ON DUPLICATE KEY UPDATE
    discontinuation_reason         = VALUES(discontinuation_reason),
    effective_discontinuation_date = VALUES(effective_discontinuation_date),
    date_last_modified             = VALUES(date_last_modified);

  SET rows_affected = ROW_COUNT();

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_patient_program_discontinuation', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed Program Discontinuation data", CONCAT("Time: ", NOW());
END