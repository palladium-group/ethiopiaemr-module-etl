-- EthiopiaEMR ETL Stored Procedures
-- Incremental sync: each procedure accepts a last_sync DATETIME parameter.
-- Only records created or changed since last_sync are processed.
-- On first run (last_sync = NULL), all records are loaded (full load).
-- After each table sync, etl_sync_log is updated with the new timestamp.
-- Call sp_populate_all_etl() — it reads last_sync from etl_sync_log automatically.

-- -----------------------------------------------------------------------
-- sp_populate_etl_patient_demographics
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_populate_etl_patient_demographics $$
CREATE PROCEDURE sp_populate_etl_patient_demographics(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing patient demographics", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_patient_demographics (
    patient_id, uuid, given_name, middle_name, family_name,
    Gender, DOB, dead, cause_of_death, date_created, date_last_modified,
    voided, death_date
  )
  SELECT
    p.person_id, p.uuid, p.given_name, p.middle_name, p.family_name,
    p.gender, p.birthdate, p.dead, p.cause_of_death, p.date_created,
    IF((p.date_last_modified = '0000-00-00 00:00:00' OR p.date_last_modified = p.date_created), NULL, p.date_last_modified),
    p.voided, p.death_date
  FROM (
    SELECT
      p.person_id, p.uuid,
      pn.given_name, pn.middle_name, pn.family_name,
      p.gender, p.birthdate, p.dead, p.cause_of_death, p.date_created,
      GREATEST(IFNULL(p.date_changed, '0000-00-00 00:00:00'), IFNULL(pn.date_changed, '0000-00-00 00:00:00')) AS date_last_modified,
      p.voided, p.death_date
    FROM openmrs.person p
    LEFT JOIN openmrs.patient pa ON pa.patient_id = p.person_id
    LEFT JOIN openmrs.person_name pn ON pn.person_id = p.person_id AND pn.voided = 0
    WHERE p.voided = 0
      AND (last_sync IS NULL OR p.date_created >= last_sync OR p.date_changed >= last_sync
           OR pn.date_created >= last_sync OR pn.date_changed >= last_sync)
    GROUP BY p.person_id
  ) p
  ON DUPLICATE KEY UPDATE
    given_name         = p.given_name,
    middle_name        = p.middle_name,
    family_name        = p.family_name,
    dead               = p.dead,
    cause_of_death     = p.cause_of_death,
    date_last_modified = p.date_last_modified,
    voided             = p.voided,
    death_date         = p.death_date;

  SET rows_affected = ROW_COUNT();

  UPDATE ethiopiaemr_etl.etl_patient_demographics d
  LEFT JOIN (
    SELECT
      pa.person_id,
      MAX(IF(pat.uuid = 'b2c38640-2603-4629-aebd-3b54f33f1e3a', pa.value, NULL)) AS phone_number,
      MAX(IF(pat.uuid = '830bef6d-b01f-449d-9f8d-ac0fede8dbd3', pa.value, NULL)) AS next_of_kin_name,
      MAX(IF(pat.uuid = '342a1d39-c541-4b29-8818-930916f4c2dc', pa.value, NULL)) AS next_of_kin_contact,
      MAX(IF(pat.uuid = 'd0aa9fd1-2ac5-45d8-9c5e-4317c622c8f5', pa.value, NULL)) AS next_of_kin_relationship,
      MAX(IF(pat.uuid = '8d8718c2-c2cc-11de-8d13-0010c6dffd0f', pa.value, NULL)) AS birthplace,
      MAX(IF(pat.uuid = '8d871afc-c2cc-11de-8d13-0010c6dffd0f', pa.value, NULL)) AS citizenship,
      MAX(IF(pat.uuid = 'b8d0b331-1d2d-4a9a-b741-1816f498bdb6', pa.value, NULL)) AS email_address
    FROM openmrs.person_attribute pa
    INNER JOIN openmrs.person_attribute_type pat ON pat.person_attribute_type_id = pa.person_attribute_type_id
      AND pat.uuid IN (
        'b2c38640-2603-4629-aebd-3b54f33f1e3a',
        '830bef6d-b01f-449d-9f8d-ac0fede8dbd3',
        '342a1d39-c541-4b29-8818-930916f4c2dc',
        'd0aa9fd1-2ac5-45d8-9c5e-4317c622c8f5',
        '8d8718c2-c2cc-11de-8d13-0010c6dffd0f',
        '8d871afc-c2cc-11de-8d13-0010c6dffd0f',
        'b8d0b331-1d2d-4a9a-b741-1816f498bdb6'
      )
    WHERE pa.voided = 0
      AND (last_sync IS NULL OR pa.date_created >= last_sync OR pa.date_changed >= last_sync)
    GROUP BY pa.person_id
  ) att ON att.person_id = d.patient_id
  SET
    d.phone_number             = COALESCE(att.phone_number, d.phone_number),
    d.next_of_kin              = COALESCE(att.next_of_kin_name, d.next_of_kin),
    d.next_of_kin_phone        = COALESCE(att.next_of_kin_contact, d.next_of_kin_phone),
    d.next_of_kin_relationship = COALESCE(att.next_of_kin_relationship, d.next_of_kin_relationship),
    d.birth_place              = COALESCE(att.birthplace, d.birth_place),
    d.citizenship              = COALESCE(att.citizenship, d.citizenship),
    d.email_address            = COALESCE(att.email_address, d.email_address)
  WHERE att.person_id IS NOT NULL;

  UPDATE ethiopiaemr_etl.etl_patient_demographics d
  JOIN (
    SELECT
      pi.patient_id,
      MAX(IF(pit.uuid = '05ee9cf4-7242-4a17-b4d4-00f707265c8a', pi.identifier, NULL)) AS upn,
      MAX(IF(pit.uuid = '49af6cdc-7968-4abb-bf46-de10d7f4859f', pi.identifier, NULL)) AS national_id
    FROM openmrs.patient_identifier pi
    JOIN openmrs.patient_identifier_type pit ON pi.identifier_type = pit.patient_identifier_type_id
    WHERE pi.voided = 0
      AND (last_sync IS NULL OR pi.date_created >= last_sync OR pi.date_changed >= last_sync)
    GROUP BY pi.patient_id
  ) pid ON pid.patient_id = d.patient_id
  SET d.unique_patient_no = pid.upn, d.national_id_no = pid.national_id;

  UPDATE ethiopiaemr_etl.etl_patient_demographics d
  JOIN (
    SELECT
      o.person_id,
      MAX(IF(o.concept_id = 1054, cn.name, NULL)) AS marital_status,
      MAX(IF(o.concept_id = 1712, cn.name, NULL)) AS education_level,
      MAX(IF(o.concept_id = 1542, cn.name, NULL)) AS occupation
    FROM openmrs.obs o
    JOIN openmrs.concept_name cn ON cn.concept_id = o.value_coded
      AND cn.concept_name_type = 'FULLY_SPECIFIED' AND cn.locale = 'en'
    WHERE o.concept_id IN (1054, 1712, 1542) AND o.voided = 0
      AND (last_sync IS NULL OR o.date_created >= last_sync)
    GROUP BY o.person_id
  ) pstatus ON pstatus.person_id = d.patient_id
  SET
    d.marital_status  = COALESCE(pstatus.marital_status, d.marital_status),
    d.education_level = COALESCE(pstatus.education_level, d.education_level),
    d.occupation      = COALESCE(pstatus.occupation, d.occupation);

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_patient_demographics', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed patient demographics", CONCAT("Time: ", NOW());
END $$


-- -----------------------------------------------------------------------
-- sp_populate_etl_hiv_enrollment
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_populate_etl_hiv_enrollment $$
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
END $$


-- -----------------------------------------------------------------------
-- sp_populate_etl_hiv_followup
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_populate_etl_hiv_followup $$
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
END $$


-- -----------------------------------------------------------------------
-- sp_drug_event
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_drug_event $$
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
END $$


-- -----------------------------------------------------------------------
-- sp_populate_etl_program_discontinuation
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_populate_etl_program_discontinuation $$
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
END $$


-- -----------------------------------------------------------------------
-- sp_populate_all_etl
-- Reads the oldest last_sync from etl_sync_log so no table falls behind.
-- NULL = full load (first run or after manual log clear).
-- -----------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_populate_all_etl $$
CREATE PROCEDURE sp_populate_all_etl()
BEGIN
  DECLARE v_last_sync DATETIME;
  SET SESSION sql_mode = '';

  SELECT MIN(last_sync) INTO v_last_sync
  FROM ethiopiaemr_etl.etl_sync_log
  WHERE sync_status = 'success';

  SELECT CONCAT("ETL sync starting, last_sync=", IFNULL(v_last_sync, 'FULL LOAD')), CONCAT("Time: ", NOW());

  CALL sp_populate_etl_patient_demographics(v_last_sync);
  CALL sp_populate_etl_hiv_enrollment(v_last_sync);
  CALL sp_populate_etl_hiv_followup(v_last_sync);
  CALL sp_drug_event(v_last_sync);
  CALL sp_populate_etl_program_discontinuation(v_last_sync);

  SELECT "ETL sync complete", CONCAT("Time: ", NOW());
END $$
