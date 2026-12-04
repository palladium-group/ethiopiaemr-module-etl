CREATE PROCEDURE sp_etl_find_changed_encounters(IN last_sync DATETIME)
BEGIN
  -- Fills the caller's temporary table _etl_changed_enc (encounter_id INT
  -- PRIMARY KEY) with the encounters of the forms listed in the caller's
  -- temporary table _etl_forms (form_id INT PRIMARY KEY) that need rebuilding:
  -- all of them when last_sync is NULL, otherwise those whose encounter, obs,
  -- person, patient or patient identifier was created, changed or voided at or
  -- after last_sync.
  IF last_sync IS NULL THEN
    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id;
  ELSE
    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id
    WHERE e.date_created >= last_sync OR e.date_changed >= last_sync OR e.date_voided >= last_sync;

    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT DISTINCT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id
    INNER JOIN obs o ON o.encounter_id = e.encounter_id
    WHERE o.date_created >= last_sync OR o.date_voided >= last_sync;

    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id
    INNER JOIN person p ON p.person_id = e.patient_id
    WHERE p.date_changed >= last_sync OR p.date_voided >= last_sync;

    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id
    INNER JOIN patient pt ON pt.patient_id = e.patient_id
    WHERE pt.date_changed >= last_sync OR pt.date_voided >= last_sync;

    INSERT IGNORE INTO _etl_changed_enc (encounter_id)
    SELECT DISTINCT e.encounter_id FROM encounter e
    INNER JOIN _etl_forms f ON f.form_id = e.form_id
    INNER JOIN patient_identifier pi ON pi.patient_id = e.patient_id
    WHERE pi.date_created >= last_sync OR pi.date_changed >= last_sync OR pi.date_voided >= last_sync;
  END IF;
END
