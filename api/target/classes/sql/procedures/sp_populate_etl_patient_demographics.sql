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
END