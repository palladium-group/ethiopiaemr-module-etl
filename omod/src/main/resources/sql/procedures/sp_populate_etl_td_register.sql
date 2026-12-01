CREATE PROCEDURE sp_populate_etl_td_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "TTI Immunization" (uuid 097fbc8c-4443-4cb4-aa41-82d81c8467d0).
  -- The register row is per-PATIENT: the paper Td register tracks one woman's
  -- TT1..TT5 doses across visits, and the form models each dose as an obs
  -- group (TT1..TT5 group concepts) containing a SHARED "Date Given" date
  -- concept. The pivot therefore joins the date obs to its parent group obs
  -- (obs_group_id) and distinguishes doses by the group's concept.
  --
  -- Per the report gap analysis, the form has no pregnant/non-pregnant split,
  -- no address block, no registration date and no remark field: the TT1..TT5
  -- dates feed the register's PREGNANT Td columns and the rest stay NULL in
  -- the report SQL (they are not even declared here).
  --
  -- Identification (MRN / name / dob) is patient-level, from the patient
  -- registration tables — the form captures none of it.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form       INT;  -- TTI Immunization form 097fbc8c-…
  DECLARE c_date_given INT;  -- Date Given (shared by all groups) 1b2c3d4e-…
  DECLARE g_tt1        INT;  -- TT1 group 77c9a7b2-…
  DECLARE g_tt2        INT;  -- TT2 group 027eb50d-…
  DECLARE g_tt3        INT;  -- TT3 group e3594955-…
  DECLARE g_tt4        INT;  -- TT4 group c9aaa257-…
  DECLARE g_tt5        INT;  -- TT5 group 61269792-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing Td register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = '097fbc8c-4443-4cb4-aa41-82d81c8467d0' LIMIT 1;

  SELECT concept_id INTO c_date_given FROM concept WHERE uuid = '1b2c3d4e-5d64-40fe-7c89-3456789abcd5' LIMIT 1;
  SELECT concept_id INTO g_tt1        FROM concept WHERE uuid = '77c9a7b2-5eae-484f-ab30-7a0eafdcc31e' LIMIT 1;
  SELECT concept_id INTO g_tt2        FROM concept WHERE uuid = '027eb50d-561c-4a89-b8b8-6ea7ccaaf279' LIMIT 1;
  SELECT concept_id INTO g_tt3        FROM concept WHERE uuid = 'e3594955-dde9-4992-8ed2-71e53e016761' LIMIT 1;
  SELECT concept_id INTO g_tt4        FROM concept WHERE uuid = 'c9aaa257-8af8-4c95-8f47-1defe72296a3' LIMIT 1;
  SELECT concept_id INTO g_tt5        FROM concept WHERE uuid = '61269792-c93b-4b36-972b-e08f67d154ce' LIMIT 1;

  -- Guard: the register is scoped to the TTI Immunization form so the shared
  -- Date Given concept reused on another form cannot leak foreign encounters
  -- into the register. If the form is not installed, the run is skipped and logged.
  IF c_form IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_td_register', 'skipped', 'form uuid 097fbc8c-4443-4cb4-aa41-82d81c8467d0 (TTI Immunization) not found in form table');
    LEAVE proc;
  END IF;

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the
  -- dynamic INSERT below. A NULL inlined via CONCAT would make the whole
  -- statement NULL, so PREPARE would fail and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column.
  SET c_date_given = IFNULL(c_date_given, -1);
  SET g_tt1        = IFNULL(g_tt1, -1);
  SET g_tt2        = IFNULL(g_tt2, -1);
  SET g_tt3        = IFNULL(g_tt3, -1);
  SET g_tt4        = IFNULL(g_tt4, -1);
  SET g_tt5        = IFNULL(g_tt5, -1);

  -- Affected patients: any patient with a TTI Immunization encounter whose
  -- data changed since last_sync. The row is per-patient, so we must
  -- recompute the full pivot for the patient (editing one dose otherwise
  -- produces a partial row).
  DROP TEMPORARY TABLE IF EXISTS _td_affected_patients;
  CREATE TEMPORARY TABLE _td_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _td_affected_patients (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  LEFT JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id = c_form
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_td_register r ',
                  'INNER JOIN _td_affected_patients a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-patient rebuild. The INSERT is wrapped in dynamic SQL only to template
  -- the ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE uses a
  -- derived-table alias (new_row) instead of the deprecated VALUES().
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_td_register (
    patient_id, first_encounter_id, uuid, visit_date,
    mrn, client_name, dob,
    td1_pregnant, td2_pregnant, td3_pregnant, td4_pregnant, td5_pregnant,
    date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      agg.patient_id,
      agg.first_encounter_id,
      fe.uuid,
      fn_local_date(fe.encounter_datetime)                                        AS visit_date,
      (SELECT hid.identifier FROM patient_identifier hid
         WHERE hid.patient_id = agg.patient_id AND hid.voided = 0
           AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
         ORDER BY hid.preferred DESC, hid.patient_identifier_id
         LIMIT 1)                                                        AS mrn,
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS client_name,
      p.birthdate                                                        AS dob,
      agg.td1_pregnant, agg.td2_pregnant, agg.td3_pregnant, agg.td4_pregnant, agg.td5_pregnant,
      fe.date_created,
      agg.date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.patient_id,
        -- Earliest TTI encounter for the patient (registration proxy). Chosen
        -- by encounter_datetime, tie-broken by encounter_id, so first_encounter_id
        -- and visit_date always describe the SAME encounter even when a later-
        -- created encounter is back-dated to an earlier clinical date.
        (SELECT fe2.encounter_id FROM encounter fe2
           WHERE fe2.patient_id = e.patient_id AND fe2.form_id = ', c_form, ' AND fe2.voided = 0
           ORDER BY fe2.encounter_datetime, fe2.encounter_id LIMIT 1) AS first_encounter_id,
        -- Latest real modification across ALL of the patient''s TTI encounters
        -- (NULL when none were edited). The register row aggregates several
        -- encounters, so editing a later dose must move date_last_modified.
        MAX(IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed)) AS date_last_modified,
        MAX(IF(og.concept_id = ', g_tt1, ', fn_local_date(o.value_datetime), NULL)) AS td1_pregnant,
        MAX(IF(og.concept_id = ', g_tt2, ', fn_local_date(o.value_datetime), NULL)) AS td2_pregnant,
        MAX(IF(og.concept_id = ', g_tt3, ', fn_local_date(o.value_datetime), NULL)) AS td3_pregnant,
        MAX(IF(og.concept_id = ', g_tt4, ', fn_local_date(o.value_datetime), NULL)) AS td4_pregnant,
        MAX(IF(og.concept_id = ', g_tt5, ', fn_local_date(o.value_datetime), NULL)) AS td5_pregnant
      FROM encounter e
      LEFT JOIN obs o  ON o.encounter_id = e.encounter_id AND o.voided = 0
                      AND o.concept_id = ', c_date_given, '
      LEFT JOIN obs og ON og.obs_id = o.obs_group_id AND og.voided = 0
      WHERE e.voided = 0
        AND e.form_id = ', c_form, '
        AND e.patient_id IN (SELECT patient_id FROM _td_affected_patients)
      GROUP BY e.patient_id
    ) agg
    INNER JOIN encounter fe  ON fe.encounter_id = agg.first_encounter_id
    -- Td/Tetanus register is row-per-WOMAN; exclude any non-female patient who
    -- happens to have a TTI Immunization encounter. A previously-inserted male
    -- row is deleted (affected-patient DELETE) and simply not re-inserted here.
    INNER JOIN person p      ON p.person_id = agg.patient_id AND p.voided = 0 AND p.gender = ''F''
    LEFT JOIN person_name pn ON pn.person_id = agg.patient_id AND pn.voided = 0 AND pn.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    first_encounter_id = new_row.first_encounter_id,
    uuid               = new_row.uuid,
    visit_date         = new_row.visit_date,
    mrn                = new_row.mrn,
    client_name        = new_row.client_name,
    dob                = new_row.dob,
    td1_pregnant       = new_row.td1_pregnant,
    td2_pregnant       = new_row.td2_pregnant,
    td3_pregnant       = new_row.td3_pregnant,
    td4_pregnant       = new_row.td4_pregnant,
    td5_pregnant       = new_row.td5_pregnant,
    date_created       = new_row.date_created,
    date_last_modified = new_row.date_last_modified,
    voided             = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _td_affected_patients;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_td_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed Td register", CONCAT("Time: ", NOW());
END
