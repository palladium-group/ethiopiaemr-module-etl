CREATE PROCEDURE sp_populate_etl_immunization_register(IN last_sync DATETIME)
BEGIN
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  SET SESSION sql_mode = '';
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing immunization register", CONCAT("Time: ", NOW());

  INSERT INTO ethiopiaemr_etl.etl_immunization_register (
    encounter_id, patient_id, uuid, visit_date,
    infant_mrn, infant_name, dob, sex, mother_name,
    woreda, kebele, gott, house_no,
    bcg_date, opv_0, opv_1, opv_2, opv_3,
    dpt_hepb_hib_1, dpt_hepb_hib_2, dpt_hepb_hib_3,
    pcv_1, pcv_2, pcv_3, rota_1, rota_2, ipv, measles_1, measles_2,
    fully_immunized,
    date_created, date_last_modified, voided
  )
  SELECT
    e.encounter_id,
    e.patient_id,
    e.uuid,
    DATE(e.encounter_datetime)                                             AS visit_date,
    COALESCE(hid.identifier, omrsid.identifier)                            AS infant_mrn,
    TRIM(CONCAT_WS(' ', pn.given_name, pn.middle_name, pn.family_name))    AS infant_name,
    p.birthdate                                                            AS dob,
    p.gender                                                               AS sex,
    o.mother_name,
    o.woreda, o.kebele, o.gott, o.house_no,
    o.bcg_date, o.opv_0, o.opv_1, o.opv_2, o.opv_3,
    o.dpt_hepb_hib_1, o.dpt_hepb_hib_2, o.dpt_hepb_hib_3,
    o.pcv_1, o.pcv_2, o.pcv_3, o.rota_1, o.rota_2, o.ipv, o.measles_1, o.measles_2,
    CASE o.fully_immunized_coded
      WHEN (SELECT concept_id FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'Yes'
      WHEN (SELECT concept_id FROM concept WHERE uuid = '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'No'
      WHEN (SELECT concept_id FROM concept WHERE uuid = '1067AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'Unknown'
      ELSE NULL
    END                                                                    AS fully_immunized,
    e.date_created,
    IF((e.date_changed = '0000-00-00 00:00:00' OR e.date_changed = e.date_created), NULL, e.date_changed) AS date_last_modified,
    e.voided
  FROM encounter e
  INNER JOIN person p
    ON p.person_id = e.patient_id AND p.voided = 0
  LEFT JOIN person_name pn
    ON pn.person_id = e.patient_id AND pn.voided = 0 AND pn.preferred = 1
  LEFT JOIN patient_identifier hid
    ON hid.patient_id = e.patient_id AND hid.voided = 0
    AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = 'cce42242-9e55-40a6-8739-1e6be1369bbe' LIMIT 1)
  LEFT JOIN patient_identifier omrsid
    ON omrsid.patient_id = e.patient_id AND omrsid.voided = 0
    AND omrsid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = 'dfacd928-0370-4315-99d7-6ec1c9f7ae76' LIMIT 1)
  INNER JOIN (
    SELECT
      o.encounter_id,
      MAX(IF(c.uuid = '8b2c3d4e-5f60-7890-1234-567890abcde1', o.value_text, NULL))     AS mother_name,
      MAX(IF(c.uuid = '25677889-9001-7893-1237-9012345f0123', o.value_text, NULL))     AS woreda,
      MAX(IF(c.uuid = '1e5f6071-8293-0123-4567-890123abcde4', o.value_text, NULL))     AS kebele,
      MAX(IF(c.uuid = '2f607182-9304-1234-5678-901234abcde5', o.value_numeric, NULL))  AS gott,
      MAX(IF(c.uuid = '3071a2b3-0415-2345-6789-012345abcde6', o.value_text, NULL))     AS house_no,
      MAX(IF(c.uuid = '4182b3c4-1526-3456-7890-123456abcde7', DATE(o.value_datetime), NULL)) AS bcg_date,
      MAX(IF(c.uuid = '5293c4d5-2637-4567-8901-234567abcde8', DATE(o.value_datetime), NULL)) AS opv_0,
      MAX(IF(c.uuid = '6304d5e6-3748-5678-9012-345678abcde9', DATE(o.value_datetime), NULL)) AS opv_1,
      MAX(IF(c.uuid = '7415e6f7-4859-6789-0123-456789abcdea', DATE(o.value_datetime), NULL)) AS opv_2,
      MAX(IF(c.uuid = '8526f708-5960-7890-1234-567890abcdeb', DATE(o.value_datetime), NULL)) AS opv_3,
      MAX(IF(c.uuid = '0748192b-7182-9012-3456-789012abcded', DATE(o.value_datetime), NULL)) AS dpt_hepb_hib_1,
      MAX(IF(c.uuid = '1859203c-8293-0123-4567-890123abcdee', DATE(o.value_datetime), NULL)) AS dpt_hepb_hib_2,
      MAX(IF(c.uuid = '2960314d-9304-1234-5678-901234abcdef', DATE(o.value_datetime), NULL)) AS dpt_hepb_hib_3,
      MAX(IF(c.uuid = '4182536f-1526-3456-7890-123456abcdf1', DATE(o.value_datetime), NULL)) AS pcv_1,
      MAX(IF(c.uuid = '5293647a-2637-4567-8901-234567abcdf2', DATE(o.value_datetime), NULL)) AS pcv_2,
      MAX(IF(c.uuid = '6304758b-3748-5678-9012-345678abcdf3', DATE(o.value_datetime), NULL)) AS pcv_3,
      MAX(IF(c.uuid = '7415869c-4859-6789-0123-456789abcdf4', DATE(o.value_datetime), NULL)) AS rota_1,
      MAX(IF(c.uuid = '8526970d-5960-7890-1234-567890abcdf5', DATE(o.value_datetime), NULL)) AS rota_2,
      MAX(IF(c.uuid = '9637081a-6071-8901-2345-678901abcdec', DATE(o.value_datetime), NULL)) AS ipv,
      MAX(IF(c.uuid = '9637081e-6071-8901-2345-678901abcdf6', DATE(o.value_datetime), NULL)) AS measles_1,
      MAX(IF(c.uuid = '0748192f-7182-9012-3456-789012abcdf7', DATE(o.value_datetime), NULL)) AS measles_2,
      MAX(IF(c.uuid = '3071425c-0415-2345-6789-012345abcdfa', o.value_coded, NULL))     AS fully_immunized_coded
    FROM obs o
    INNER JOIN concept c ON c.concept_id = o.concept_id
    WHERE o.voided = 0
    GROUP BY o.encounter_id
  ) o ON o.encounter_id = e.encounter_id
  WHERE e.voided = 0
    AND e.form_id = (SELECT form_id FROM form WHERE uuid = '9d7c16d2-6808-4b4a-b192-a2073bc2a9e7' LIMIT 1)
    AND (last_sync IS NULL OR e.date_created >= last_sync OR e.date_changed >= last_sync)
  ON DUPLICATE KEY UPDATE
    visit_date         = VALUES(visit_date),
    infant_mrn         = VALUES(infant_mrn),
    infant_name        = VALUES(infant_name),
    dob                = VALUES(dob),
    sex                = VALUES(sex),
    mother_name        = VALUES(mother_name),
    woreda             = VALUES(woreda),
    kebele             = VALUES(kebele),
    gott               = VALUES(gott),
    house_no           = VALUES(house_no),
    bcg_date           = VALUES(bcg_date),
    opv_0              = VALUES(opv_0),
    opv_1              = VALUES(opv_1),
    opv_2              = VALUES(opv_2),
    opv_3              = VALUES(opv_3),
    dpt_hepb_hib_1     = VALUES(dpt_hepb_hib_1),
    dpt_hepb_hib_2     = VALUES(dpt_hepb_hib_2),
    dpt_hepb_hib_3     = VALUES(dpt_hepb_hib_3),
    pcv_1              = VALUES(pcv_1),
    pcv_2              = VALUES(pcv_2),
    pcv_3              = VALUES(pcv_3),
    rota_1             = VALUES(rota_1),
    rota_2             = VALUES(rota_2),
    ipv                = VALUES(ipv),
    measles_1          = VALUES(measles_1),
    measles_2          = VALUES(measles_2),
    fully_immunized    = VALUES(fully_immunized),
    date_last_modified = VALUES(date_last_modified),
    voided             = VALUES(voided);

  SET rows_affected = ROW_COUNT();

  INSERT INTO ethiopiaemr_etl.etl_sync_log (table_name, sync_status, last_sync, duration_ms, records_processed)
  VALUES ('etl_immunization_register', 'success', NOW(),
          (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, rows_affected)
  ON DUPLICATE KEY UPDATE
    sync_status = 'success', last_sync = NOW(),
    duration_ms = (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time,
    records_processed = rows_affected;

  SELECT "Completed immunization register", CONCAT("Time: ", NOW());
END
