CREATE PROCEDURE sp_drug_event(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing Drug Event Data", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_drug_event (
    uuid, patient_id, date_started, visit_date, provider, encounter_id,
    program, regimen, regimen_name, regimen_line,
    discontinued, regimen_stopped, regimen_discontinued,
    date_discontinued, reason_discontinued, reason_discontinued_other,
    date_created, date_last_modified
  )
  SELECT
    e.uuid, e.patient_id, e.encounter_datetime, e.encounter_datetime,
    e.creator, e.encounter_id,
    MAX(IF(o.concept_id = 1255, 'HIV', IF(o.concept_id = 1268, 'TB', NULL))) AS program,
    MAX(IF(o.concept_id = 1193, (
      CASE o.value_coded
        WHEN 162565 THEN '3TC/NVP/TDF'   WHEN 164505 THEN 'TDF/3TC/EFV'
        WHEN 1652   THEN 'AZT/3TC/NVP'   WHEN 160124 THEN 'AZT/3TC/EFV'
        WHEN 164968 THEN 'AZT/3TC/DTG'   WHEN 164969 THEN 'TDF/3TC/DTG'
        WHEN 164970 THEN 'ABC/3TC/DTG'   WHEN 162561 THEN 'AZT/3TC/LPV/r'
        WHEN 164511 THEN 'AZT/3TC/ATV/r' WHEN 162201 THEN 'TDF/3TC/LPV/r'
        WHEN 164512 THEN 'TDF/3TC/ATV/r' WHEN 162200 THEN 'ABC/3TC/LPV/r'
        WHEN 162199 THEN 'ABC/3TC/NVP'   WHEN 162563 THEN 'ABC/3TC/EFV'
        WHEN 1675   THEN 'RHZE'          WHEN 768    THEN 'RHZ'
        WHEN 1674   THEN 'SRHZE'
        ELSE ''
      END
    ), NULL)) AS regimen,
    MAX(IF(o.concept_id = 1193, (
      CASE o.value_coded
        WHEN 162565 THEN '3TC+NVP+TDF'   WHEN 164505 THEN 'TDF+3TC+EFV'
        WHEN 1652   THEN 'AZT+3TC+NVP'   WHEN 160124 THEN 'AZT+3TC+EFV'
        WHEN 164968 THEN 'AZT+3TC+DTG'   WHEN 164969 THEN 'TDF+3TC+DTG'
        WHEN 164970 THEN 'ABC+3TC+DTG'   WHEN 162561 THEN 'AZT+3TC+LPV/r'
        WHEN 164511 THEN 'AZT+3TC+ATV/r' WHEN 162201 THEN 'TDF+3TC+LPV/r'
        WHEN 164512 THEN 'TDF+3TC+ATV/r' WHEN 162200 THEN 'ABC+3TC+LPV/r'
        WHEN 162199 THEN 'ABC+3TC+NVP'   WHEN 162563 THEN 'ABC+3TC+EFV'
        WHEN 1675   THEN 'RHZE'          WHEN 768    THEN 'RHZ'
        WHEN 1674   THEN 'SRHZE'
        ELSE ''
      END
    ), NULL)) AS regimen_name,
    MAX(IF(o.concept_id = 164855, (
      CASE o.value_coded
        WHEN 163104 THEN 'First line'
        WHEN 163105 THEN 'Second line'
        WHEN 163106 THEN 'Third line'
        ELSE NULL
      END
    ), NULL)) AS regimen_line,
    MAX(IF(o.concept_id = 1193 AND o.value_coded IS NOT NULL, 0, NULL)) AS discontinued,
    MAX(IF(o.concept_id = 1255 AND o.value_coded = 1260, 1, 0)) AS regimen_stopped,
    NULL AS regimen_discontinued,
    MAX(IF(o.concept_id = 1191, DATE(o.value_datetime), NULL)) AS date_discontinued,
    MAX(IF(o.concept_id = 1252, o.value_coded, NULL)) AS reason_discontinued,
    NULL AS reason_discontinued_other,
    e.date_created,
    IF(MAX(o.date_created) > MIN(e.date_created), MAX(o.date_created), NULL) AS date_last_modified
  FROM openmrs.encounter e
  INNER JOIN openmrs.person p ON p.person_id = e.patient_id AND p.voided = 0
  INNER JOIN openmrs.encounter_type et ON et.encounter_type_id = e.encounter_type
    AND et.uuid = '7dffc392-13e7-11e9-ab14-d663bd873d93'
  INNER JOIN openmrs.obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    AND o.concept_id IN (1255, 1268, 1193, 164855, 1191, 1252, 1260)
  WHERE e.voided = 0
    AND (last_sync IS NULL OR e.date_created >= last_sync OR e.date_changed >= last_sync)
  GROUP BY e.patient_id, e.encounter_id
  ON DUPLICATE KEY UPDATE
    date_last_modified = VALUES(date_last_modified),
    regimen            = VALUES(regimen),
    date_discontinued  = VALUES(date_discontinued);

  SET rows_affected = ROW_COUNT();

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_drug_event', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed Drug Event data", CONCAT("Time: ", NOW());
END