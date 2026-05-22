CREATE PROCEDURE sp_populate_etl_hiv_followup(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing HIV Followup data", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_patient_hiv_followup (
    uuid, patient_id, visit_id, visit_date, location_id, encounter_id,
    encounter_provider, date_created, date_last_modified,
    visit_scheduled, person_present, weight, systolic_pressure, diastolic_pressure,
    height, temperature, pulse_rate, respiratory_rate, oxygen_saturation, muac,
    nutritional_status, population_type, key_population_type, who_stage,
    presenting_complaints, on_anti_tb_drugs, on_ipt, ever_on_ipt, screened_for_tb,
    tb_status, pregnancy_status, breastfeeding, wants_pregnancy,
    family_planning_status, family_planning_method,
    ctx_adherence, ctx_dispensed, inh_dispensed, arv_adherence,
    condom_provided, pwp_disclosure, pwp_partner_tested,
    next_appointment_date, stability, differentiated_care, voided
  )
  SELECT
    e.uuid, e.patient_id, e.visit_id, DATE(e.encounter_datetime) AS visit_date,
    e.location_id, e.encounter_id, e.creator, e.date_created,
    IF(MAX(o.date_created) > MIN(e.date_created), MAX(o.date_created), NULL) AS date_last_modified,
    MAX(IF(o.concept_id = 1246, o.value_coded, NULL)) AS visit_scheduled,
    MAX(IF(o.concept_id = 161643, o.value_coded, NULL)) AS person_present,
    MAX(IF(o.concept_id = 5089, o.value_numeric, NULL)) AS weight,
    MAX(IF(o.concept_id = 5085, o.value_numeric, NULL)) AS systolic_pressure,
    MAX(IF(o.concept_id = 5086, o.value_numeric, NULL)) AS diastolic_pressure,
    MAX(IF(o.concept_id = 5090, o.value_numeric, NULL)) AS height,
    MAX(IF(o.concept_id = 5088, o.value_numeric, NULL)) AS temperature,
    MAX(IF(o.concept_id = 5087, o.value_numeric, NULL)) AS pulse_rate,
    MAX(IF(o.concept_id = 5242, o.value_numeric, NULL)) AS respiratory_rate,
    MAX(IF(o.concept_id = 5092, o.value_numeric, NULL)) AS oxygen_saturation,
    MAX(IF(o.concept_id = 1343, o.value_numeric, NULL)) AS muac,
    MAX(IF(o.concept_id = 163515, o.value_coded, NULL)) AS nutritional_status,
    MAX(IF(o.concept_id = 164930, o.value_coded, NULL)) AS population_type,
    MAX(IF(o.concept_id = 160581, o.value_coded, NULL)) AS key_population_type,
    MAX(IF(o.concept_id = 5356, o.value_coded, NULL)) AS who_stage,
    MAX(IF(o.concept_id = 1154, o.value_coded, NULL)) AS presenting_complaints,
    MAX(IF(o.concept_id = 164948, o.value_coded, NULL)) AS on_anti_tb_drugs,
    MAX(IF(o.concept_id = 164949, o.value_coded, NULL)) AS on_ipt,
    MAX(IF(o.concept_id = 164950, o.value_coded, NULL)) AS ever_on_ipt,
    MAX(IF(o.concept_id = 1729 AND o.value_coded IN (159799, 1494, 832, 133027, 124068, 116334, 1066), 'Yes', 'No')) AS screened_for_tb,
    MAX(IF(o.concept_id = 1659, o.value_coded, NULL)) AS tb_status,
    MAX(IF(o.concept_id = 5272, o.value_coded, NULL)) AS pregnancy_status,
    MAX(IF(o.concept_id = 5632, o.value_coded, NULL)) AS breastfeeding,
    MAX(IF(o.concept_id = 164933, o.value_coded, NULL)) AS wants_pregnancy,
    MAX(IF(o.concept_id = 160653, o.value_coded, NULL)) AS family_planning_status,
    MAX(IF(o.concept_id = 374, o.value_coded, NULL)) AS family_planning_method,
    MAX(IF(o.concept_id = 161652, o.value_coded, NULL)) AS ctx_adherence,
    MAX(IF(o.concept_id = 162229 OR (o.concept_id = 1282 AND o.value_coded = 105281), o.value_coded, NULL)) AS ctx_dispensed,
    MAX(IF(o.concept_id = 162230, o.value_coded, NULL)) AS inh_dispensed,
    MAX(IF(o.concept_id = 1658, o.value_coded, NULL)) AS arv_adherence,
    MAX(IF(o.concept_id = 159777, o.value_coded, NULL)) AS condom_provided,
    MAX(IF(o.concept_id = 159423, o.value_coded, NULL)) AS pwp_disclosure,
    MAX(IF(o.concept_id = 161557, o.value_coded, NULL)) AS pwp_partner_tested,
    MAX(IF(o.concept_id = 5096, DATE(o.value_datetime), NULL)) AS next_appointment_date,
    MAX(IF(o.concept_id = 1855, o.value_coded, NULL)) AS stability,
    MAX(IF(o.concept_id IN (164946, 165287), o.value_coded, NULL)) AS differentiated_care,
    e.voided
  FROM openmrs.encounter e
  INNER JOIN openmrs.person p ON p.person_id = e.patient_id AND p.voided = 0
  INNER JOIN openmrs.encounter_type et ON et.encounter_type_id = e.encounter_type
    AND et.uuid IN (
      '465a92f2-baf8-42e9-9612-53064be868e8',
      'a0034eee-1940-4e35-847f-97537a35d05e'
    )
  LEFT JOIN openmrs.obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
    AND o.concept_id IN (1282, 1246, 161643, 5089, 5085, 5086, 5090, 5088, 5087, 5242, 5092,
                         1343, 163515, 5356, 5272, 5632, 160653, 374, 161652, 162229, 162230,
                         1658, 159423, 161557, 159777, 160581, 5096, 1154, 164930, 164948,
                         164949, 164950, 1729, 164933, 1659, 164946, 165287, 1246, 1855)
  WHERE e.voided = 0
    AND (last_sync IS NULL OR e.date_created >= last_sync OR e.date_changed >= last_sync)
  GROUP BY e.patient_id, DATE(e.encounter_datetime)
  ON DUPLICATE KEY UPDATE
    visit_date            = VALUES(visit_date),
    pregnancy_status      = VALUES(pregnancy_status),
    next_appointment_date = VALUES(next_appointment_date),
    arv_adherence         = VALUES(arv_adherence),
    weight                = VALUES(weight),
    date_last_modified    = VALUES(date_last_modified),
    voided                = VALUES(voided);

  SET rows_affected = ROW_COUNT();

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_patient_hiv_followup', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed HIV Followup data", CONCAT("Time: ", NOW());
END