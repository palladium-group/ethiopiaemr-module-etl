CREATE PROCEDURE sp_populate_etl_hiv_enrollment(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing HIV Enrollment data", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_hiv_enrollment (
    patient_id, uuid, visit_id, visit_date, location_id, encounter_id,
    encounter_provider, date_created, date_last_modified,
    patient_type, date_first_enrolled_in_care, entry_point,
    transfer_in_date, facility_transferred_from, district_transferred_from,
    previous_regimen, date_started_art_at_transferring_facility,
    date_confirmed_hiv_positive, facility_confirmed_hiv_positive,
    arv_status, ever_on_pmtct, ever_on_pep, ever_on_prep, ever_on_haart,
    cd4_test_result, cd4_test_date, viral_load_test_result, viral_load_test_date,
    who_stage, name_of_treatment_supporter, relationship_of_treatment_supporter,
    treatment_supporter_telephone, treatment_supporter_address,
    in_school, orphan, date_of_discontinuation, discontinuation_reason, voided
  )
  SELECT
    e.patient_id, e.uuid, e.visit_id, e.encounter_datetime AS visit_date,
    e.location_id, e.encounter_id, e.creator, e.date_created,
    IF(MAX(o.date_created) > MIN(e.date_created), MAX(o.date_created), NULL) AS date_last_modified,
    MAX(IF(o.concept_id IN (164932), o.value_coded, IF(o.concept_id = 160563 AND o.value_coded = 1065, 160563, NULL))) AS patient_type,
    MAX(IF(o.concept_id = 160555, o.value_datetime, NULL)) AS date_first_enrolled_in_care,
    MAX(IF(o.concept_id = 160540, o.value_coded, NULL)) AS entry_point,
    MAX(IF(o.concept_id = 160534, o.value_datetime, NULL)) AS transfer_in_date,
    MAX(IF(o.concept_id = 160535, LEFT(TRIM(o.value_text), 100), NULL)) AS facility_transferred_from,
    MAX(IF(o.concept_id = 161551, LEFT(TRIM(o.value_text), 100), NULL)) AS district_transferred_from,
    MAX(IF(o.concept_id = 164855, o.value_coded, NULL)) AS previous_regimen,
    MAX(IF(o.concept_id = 159599, o.value_datetime, NULL)) AS date_started_art_at_transferring_facility,
    MAX(IF(o.concept_id = 160554, o.value_datetime, NULL)) AS date_confirmed_hiv_positive,
    MAX(IF(o.concept_id = 160632, LEFT(TRIM(o.value_text), 100), NULL)) AS facility_confirmed_hiv_positive,
    MAX(IF(o.concept_id = 160533, o.value_coded, NULL)) AS arv_status,
    MAX(IF(o.concept_id = 1148, o.value_coded, NULL)) AS ever_on_pmtct,
    MAX(IF(o.concept_id = 1691, o.value_coded, NULL)) AS ever_on_pep,
    MAX(IF(o.concept_id = 165269, o.value_coded, NULL)) AS ever_on_prep,
    MAX(IF(o.concept_id = 1181, o.value_coded, NULL)) AS ever_on_haart,
    MAX(IF(o.concept_id = 5497, o.value_numeric, NULL)) AS cd4_test_result,
    MAX(IF(o.concept_id = 159376, o.value_datetime, NULL)) AS cd4_test_date,
    MAX(IF(o.concept_id = 1305 AND o.value_coded = 1302, 'LDL', IF(o.concept_id = 162086, o.value_text, NULL))) AS viral_load_test_result,
    MAX(IF(o.concept_id = 163281, o.value_datetime, NULL)) AS viral_load_test_date,
    MAX(IF(o.concept_id = 5356, o.value_coded, NULL)) AS who_stage,
    MAX(IF(o.concept_id = 160638, LEFT(TRIM(o.value_text), 100), NULL)) AS name_of_treatment_supporter,
    MAX(IF(o.concept_id = 160640, o.value_coded, NULL)) AS relationship_of_treatment_supporter,
    MAX(IF(o.concept_id = 160642, LEFT(TRIM(o.value_text), 100), NULL)) AS treatment_supporter_telephone,
    MAX(IF(o.concept_id = 160641, LEFT(TRIM(o.value_text), 100), NULL)) AS treatment_supporter_address,
    MAX(IF(o.concept_id = 5629, o.value_coded, NULL)) AS in_school,
    MAX(IF(o.concept_id = 1174, o.value_coded, NULL)) AS orphan,
    MAX(IF(o.concept_id = 164384, o.value_datetime, NULL)) AS date_of_discontinuation,
    MAX(IF(o.concept_id = 161555, o.value_coded, NULL)) AS discontinuation_reason,
    e.voided
  FROM openmrs.encounter e
  INNER JOIN (
    SELECT encounter_type_id FROM openmrs.encounter_type WHERE uuid = 'de78a6be-bfc5-4634-adc3-5f1a280455cc'
  ) et ON et.encounter_type_id = e.encounter_type
  INNER JOIN openmrs.person p ON p.person_id = e.patient_id AND p.voided = 0
  LEFT JOIN openmrs.obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    AND o.concept_id IN (160555, 160540, 160534, 160535, 161551, 159599, 160554, 160632, 160533,
                         160638, 160640, 160642, 160641, 164932, 160563, 5629, 1174, 1088, 161555,
                         164855, 164384, 1148, 1691, 165269, 1181, 5356, 5497, 159376, 1305, 162086, 163281)
  WHERE e.voided = 0
    AND (last_sync IS NULL OR e.date_created >= last_sync OR e.date_changed >= last_sync)
  GROUP BY e.patient_id, e.encounter_id
  ON DUPLICATE KEY UPDATE
    visit_date         = VALUES(visit_date),
    patient_type       = VALUES(patient_type),
    entry_point        = VALUES(entry_point),
    transfer_in_date   = VALUES(transfer_in_date),
    date_last_modified = VALUES(date_last_modified),
    voided             = VALUES(voided);

  SET rows_affected = ROW_COUNT();

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_hiv_enrollment', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed HIV Enrollment data", CONCAT("Time: ", NOW());
END