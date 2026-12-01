CREATE PROCEDURE sp_populate_etl_adolescent_nutrition_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Nutrition" (uuid d2e964c9-c546-4444-8fca-5179a22c8b31).
  -- The paper Adolescent Nutrition Register has 47 columns but this form
  -- captures almost none of them. Per the report gap analysis (section 7,
  -- Adolescent Nutrition Register vs nutrition form) only two data columns are
  -- captured:
  --   * col 9  Nutritional Screening classification -> Nutritional Status obs
  --            (3d4e5f60-…): Normal/Moderate/Severe -> N / M / S. The paper's
  --            BMI, date-of-visit and U/O/Ob/VOb codes are NOT on the form.
  --   * col 47 Remark -> Remark obs 161011.
  -- Identification (mrn / name / dob / sex) is patient-level, from the patient
  -- registration tables. Deworming doses, the per-month screening grid (cols
  -- 10-21) and the weekly IFA grid (cols 23-46) have no source field and are
  -- emitted as NULL by the report SQL (not modeled here).
  --
  -- The register row is per-PATIENT: an adolescent appears once, so the latest
  -- Nutritional Status / Remark obs across the patient's Nutrition encounters
  -- win (MAX over the pivot). visit_date is the first Nutrition encounter date
  -- (registration proxy, used for the report date range).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form       INT;  -- Nutrition form d2e964c9-…
  DECLARE c_nut_status INT;  -- Nutritional Status  3d4e5f60-…
  DECLARE c_remark     INT;  -- Remark              161011
  DECLARE a_normal     INT;  -- Normal              1115
  DECLARE a_moderate   INT;  -- Moderate            1499
  DECLARE a_severe     INT;  -- Severe              1500

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing adolescent nutrition register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = 'd2e964c9-c546-4444-8fca-5179a22c8b31' LIMIT 1;

  SELECT concept_id INTO c_nut_status FROM concept WHERE uuid = '3d4e5f60-7182-9abc-d3e4-5f6071829abc' LIMIT 1;
  SELECT concept_id INTO c_remark     FROM concept WHERE uuid = '161011AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_normal     FROM concept WHERE uuid = '1115AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_moderate   FROM concept WHERE uuid = '1499AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_severe     FROM concept WHERE uuid = '1500AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Guard: the register is scoped to the Nutrition form so a shared concept
  -- (e.g. the generic Remark 161011) reused on another form cannot leak
  -- foreign encounters into the register. If the form is not installed, the
  -- run is skipped and logged.
  IF c_form IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_adolescent_nutrition_register', 'skipped', 'form uuid d2e964c9-c546-4444-8fca-5179a22c8b31 (Nutrition) not found in form table');
    LEAVE proc;
  END IF;

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the
  -- dynamic INSERT below. A NULL inlined via CONCAT would make the whole
  -- statement NULL, so PREPARE would fail and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column.
  SET c_nut_status = IFNULL(c_nut_status, -1);
  SET c_remark     = IFNULL(c_remark, -1);
  SET a_normal     = IFNULL(a_normal, -1);
  SET a_moderate   = IFNULL(a_moderate, -1);
  SET a_severe     = IFNULL(a_severe, -1);

  -- Affected patients: any patient with a Nutrition encounter whose data
  -- changed since last_sync. The row is per-patient, so we recompute the full
  -- pivot for the patient.
  DROP TEMPORARY TABLE IF EXISTS _adnut_affected_patients;
  CREATE TEMPORARY TABLE _adnut_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _adnut_affected_patients (patient_id)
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

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_adolescent_nutrition_register r ',
                  'INNER JOIN _adnut_affected_patients a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-patient rebuild. The INSERT is wrapped in dynamic SQL only to template
  -- the ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE uses a
  -- derived-table alias (new_row) instead of the deprecated VALUES().
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_adolescent_nutrition_register (
    patient_id, first_encounter_id, uuid, visit_date,
    mrn, client_name, dob, sex,
    nutritional_status, remark,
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
      p.gender                                                           AS sex,
      agg.nutritional_status,
      agg.remark,
      fe.date_created,
      agg.date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.patient_id,
        -- Earliest Nutrition encounter for the patient (registration proxy).
        -- Chosen by encounter_datetime, tie-broken by encounter_id, so
        -- first_encounter_id and visit_date always describe the SAME encounter
        -- even when a later-created encounter is back-dated.
        (SELECT fe2.encounter_id FROM encounter fe2
           WHERE fe2.patient_id = e.patient_id AND fe2.form_id = ', c_form, ' AND fe2.voided = 0
           ORDER BY fe2.encounter_datetime, fe2.encounter_id LIMIT 1) AS first_encounter_id,
        -- Latest real modification across ALL of the patient''s Nutrition
        -- encounters (NULL when none were edited).
        MAX(IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed)) AS date_last_modified,
        MAX(
          CASE WHEN o.concept_id = ', c_nut_status, ' THEN
            CASE o.value_coded
              WHEN ', a_normal,   ' THEN ''N''
              WHEN ', a_moderate, ' THEN ''M''
              WHEN ', a_severe,   ' THEN ''S''
              ELSE NULL END
          ELSE NULL END) AS nutritional_status,
        MAX(IF(o.concept_id = ', c_remark, ', o.value_text, NULL)) AS remark
      FROM encounter e
      LEFT JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
                     AND o.concept_id IN (', c_nut_status, ',', c_remark, ')
      WHERE e.voided = 0
        AND e.form_id = ', c_form, '
        AND e.patient_id IN (SELECT patient_id FROM _adnut_affected_patients)
      GROUP BY e.patient_id
    ) agg
    INNER JOIN encounter fe  ON fe.encounter_id = agg.first_encounter_id
    INNER JOIN person p      ON p.person_id = agg.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = agg.patient_id AND pn.voided = 0 AND pn.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    first_encounter_id = new_row.first_encounter_id,
    uuid               = new_row.uuid,
    visit_date         = new_row.visit_date,
    mrn                = new_row.mrn,
    client_name        = new_row.client_name,
    dob                = new_row.dob,
    sex                = new_row.sex,
    nutritional_status = new_row.nutritional_status,
    remark             = new_row.remark,
    date_created       = new_row.date_created,
    date_last_modified = new_row.date_last_modified,
    voided             = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _adnut_affected_patients;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_adolescent_nutrition_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed adolescent nutrition register", CONCAT("Time: ", NOW());
END
