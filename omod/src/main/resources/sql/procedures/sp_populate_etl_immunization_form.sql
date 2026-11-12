CREATE PROCEDURE sp_populate_etl_immunization_form(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Flattening of the O3 patient-chart IMMUNIZATIONS widget
  -- (@openmrs/esm-patient-immunizations-app). This widget is NOT an AMPATH
  -- form — it has no form JSON and writes through the FHIR Immunization
  -- resource — so encounters are scoped by ENCOUNTER TYPE rather than by form.
  -- The type uuid is read from global property fhir2.immunizationsEncounterTypeUuid
  -- (29c02aff-9a93-46c9-bf6f-48b552fcb1fa, "Immunizations") so the procedure
  -- follows whatever the FHIR module is actually configured to write.
  --
  -- SEPARATE from sp_populate_etl_immunization_register on purpose: that
  -- register is fed by the AMPATH "Routine Immunization Register" form and is
  -- pivoted row-per-patient into fixed paper-register columns. It is left
  -- untouched by this procedure.
  --
  -- ROW GRAIN: one row per DOSE. The widget stores each dose as an obs GROUP
  -- under concept 1421 IMMUNIZATION HISTORY, and ONE ENCOUNTER MAY HOLD MANY
  -- dose groups (observed in live data: a single encounter carrying BCG dose 1,
  -- IPV dose 2 and BCG dose 2). Grouping by encounter and pivoting with
  -- MAX(IF(...)) would therefore blend distinct doses into one fabricated row,
  -- so the grain here is the obs group and obs_group_id is the primary key.
  --
  -- Group members captured (all optional except as noted):
  --   984    IMMUNIZATIONS                 value_coded    -> vaccine_concept_id, vaccine_uuid
  --   1410   VACCINATION DATE              value_datetime -> vaccination_date
  --   1418   IMMUNIZATION SEQUENCE NUMBER  value_numeric  -> dose_number
  --   1419   VACCINE MANUFACTURER          value_text     -> manufacturer
  --   1420   VACCINE LOT NUMBER            value_text     -> lot_number
  --   165907 Vaccine lot expiration date   value_datetime -> lot_expiration_date
  --   161011 Free text comment             value_text     -> note
  --
  -- The widget's "Next dose date" input is NOT captured: no concept for it
  -- exists in the dictionary and it never appears as a group member, i.e. the
  -- field is never persisted to obs by the ESM.
  --
  -- No vaccine allow-list is applied. This table flattens the form rather than
  -- backing a paper register, so vaccines outside the routine schedule (HPV,
  -- Yellow Fever, Malaria, TT, …) are retained and vaccine_concept_id is kept
  -- alongside the resolved name.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE et_imm            INT;  -- Immunizations encounter type
  DECLARE et_imm_uuid       VARCHAR(38);
  DECLARE id_type_mrn       INT;  -- MRN identifier type  cce42242-…
  -- obs group parent + members
  DECLARE c_imm_history     INT;  -- 1421   IMMUNIZATION HISTORY
  DECLARE c_vaccine         INT;  -- 984    IMMUNIZATIONS
  DECLARE c_vax_date        INT;  -- 1410   VACCINATION DATE
  DECLARE c_dose_number     INT;  -- 1418   IMMUNIZATION SEQUENCE NUMBER
  DECLARE c_manufacturer    INT;  -- 1419   VACCINE MANUFACTURER
  DECLARE c_lot_number      INT;  -- 1420   VACCINE LOT NUMBER
  DECLARE c_lot_expiry      INT;  -- 165907 Vaccine lot expiration date
  DECLARE c_note            INT;  -- 161011 Free text comment

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing immunization form", CONCAT("Time: ", NOW());

  -- Resolve the encounter type the FHIR module is configured to write. Fall
  -- back to the stock uuid when the global property is absent so a tenant that
  -- never customised it still loads.
  SELECT property_value INTO et_imm_uuid
    FROM global_property WHERE property = 'fhir2.immunizationsEncounterTypeUuid' LIMIT 1;
  IF et_imm_uuid IS NULL OR et_imm_uuid = '' THEN
    SET et_imm_uuid = '29c02aff-9a93-46c9-bf6f-48b552fcb1fa';
  END IF;
  SELECT encounter_type_id INTO et_imm
    FROM encounter_type WHERE uuid = et_imm_uuid LIMIT 1;

  -- Guard: without the encounter type there is nothing to scope to, and an
  -- unscoped run would sweep in unrelated obs groups. Fail fast instead of
  -- silently producing zero rows.
  IF et_imm IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_immunization_form: immunizations encounter type (fhir2.immunizationsEncounterTypeUuid, default 29c02aff-…) not found in encounter_type';
  END IF;

  SELECT concept_id INTO c_imm_history  FROM concept WHERE uuid = '1421AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'   LIMIT 1;
  SELECT concept_id INTO c_vaccine      FROM concept WHERE uuid = '984AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'    LIMIT 1;
  SELECT concept_id INTO c_vax_date     FROM concept WHERE uuid = '1410AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'   LIMIT 1;
  SELECT concept_id INTO c_dose_number  FROM concept WHERE uuid = '1418AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'   LIMIT 1;
  SELECT concept_id INTO c_manufacturer FROM concept WHERE uuid = '1419AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'   LIMIT 1;
  SELECT concept_id INTO c_lot_number   FROM concept WHERE uuid = '1420AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'   LIMIT 1;
  SELECT concept_id INTO c_lot_expiry   FROM concept WHERE uuid = '165907AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_note         FROM concept WHERE uuid = '161011AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  IF c_imm_history IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_immunization_form: concept 1421 IMMUNIZATION HISTORY not found — the immunization obs-group parent is required';
  END IF;

  SELECT patient_identifier_type_id INTO id_type_mrn
    FROM patient_identifier_type WHERE uuid = 'cce42242-9e55-40a6-8739-1e6be1369bbe' LIMIT 1;

  -- Affected dose groups: any group whose parent obs, whose member obs, or
  -- whose encounter changed since last_sync. A member edit must resurface the
  -- whole group so the row is rebuilt with every field, not just the edited one.
  DROP TEMPORARY TABLE IF EXISTS _immform_affected_groups;
  CREATE TEMPORARY TABLE _immform_affected_groups (obs_group_id INT(11) PRIMARY KEY);

  INSERT INTO _immform_affected_groups (obs_group_id)
  SELECT DISTINCT g.obs_id
  FROM obs g
  INNER JOIN encounter e ON e.encounter_id = g.encounter_id
  LEFT JOIN obs m ON m.obs_group_id = g.obs_id
  WHERE g.concept_id = c_imm_history
    AND e.encounter_type = et_imm
    AND (last_sync IS NULL
         OR e.date_created >= last_sync
         OR e.date_changed >= last_sync
         OR e.date_voided  >= last_sync
         OR g.date_created >= last_sync
         OR g.date_voided  >= last_sync
         OR m.date_created >= last_sync
         OR m.date_voided  >= last_sync);

  -- Delete then re-insert, so a voided or emptied dose disappears rather than
  -- lingering with stale values.
  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_immunization_form r ',
                  'INNER JOIN _immform_affected_groups a ON a.obs_group_id = r.obs_group_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- The pivot/INSERT is wrapped in dynamic SQL only to template the ETL target
  -- schema. Note literal single quotes inside are doubled ('') for CONCAT.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_immunization_form (
    obs_group_id, patient_id, encounter_id, uuid, visit_date,
    vaccine_concept_id, vaccine_uuid, vaccine_name, vaccination_date, dose_number,
    manufacturer, lot_number, lot_expiration_date, note,
    mrn, patient_name, dob, sex, mother_name, mother_mrn,
    woreda, kebele, house_no,
    date_created, date_last_modified, voided
  )
  SELECT
    d.obs_group_id,
    d.patient_id,
    d.encounter_id,
    d.uuid,
    fn_local_date(d.encounter_datetime)                                              AS visit_date,
    d.vaccine_concept_id,
    vc.uuid                                                                 AS vaccine_uuid,
    vcn.name                                                                AS vaccine_name,
    d.vaccination_date,
    d.dose_number,
    d.manufacturer,
    d.lot_number,
    d.lot_expiration_date,
    d.note,
    hid.identifier                                                          AS mrn,
    TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name))    AS patient_name,
    p.birthdate                                                             AS dob,
    p.gender                                                                AS sex,
    TRIM(CONCAT_WS('' '', mpn.given_name, mpn.middle_name, mpn.family_name)) AS mother_name,
    mhid.identifier                                                         AS mother_mrn,
    pa.address4                                                             AS woreda,
    pa.address5                                                             AS kebele,
    pa.address2                                                             AS house_no,
    d.date_created,
    d.date_last_modified,
    0                                                                       AS voided
  FROM (
    SELECT
      g.obs_id                                                              AS obs_group_id,
      g.person_id                                                           AS patient_id,
      g.encounter_id,
      g.uuid,
      e.encounter_datetime,
      e.date_created,
      IF((e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created), NULL, e.date_changed) AS date_last_modified,
      MAX(IF(m.concept_id = ', IFNULL(c_vaccine, 0),      ', m.value_coded,          NULL)) AS vaccine_concept_id,
      MAX(IF(m.concept_id = ', IFNULL(c_vax_date, 0),     ', fn_local_date(m.value_datetime), NULL)) AS vaccination_date,
      MAX(IF(m.concept_id = ', IFNULL(c_dose_number, 0),  ', m.value_numeric,        NULL)) AS dose_number,
      MAX(IF(m.concept_id = ', IFNULL(c_manufacturer, 0), ', m.value_text,           NULL)) AS manufacturer,
      MAX(IF(m.concept_id = ', IFNULL(c_lot_number, 0),   ', m.value_text,           NULL)) AS lot_number,
      MAX(IF(m.concept_id = ', IFNULL(c_lot_expiry, 0),   ', fn_local_date(m.value_datetime), NULL)) AS lot_expiration_date,
      MAX(IF(m.concept_id = ', IFNULL(c_note, 0),         ', m.value_text,           NULL)) AS note
    FROM obs g
    INNER JOIN encounter e ON e.encounter_id = g.encounter_id AND e.voided = 0
    INNER JOIN obs m       ON m.obs_group_id = g.obs_id AND m.voided = 0
    WHERE g.voided = 0
      AND g.concept_id = ', c_imm_history, '
      AND e.encounter_type = ', et_imm, '
      AND g.obs_id IN (SELECT obs_group_id FROM _immform_affected_groups)
    GROUP BY g.obs_id
    -- The widget can save an entry with no vaccine and no date (observed in
    -- live data). Such a group carries no dose information at all, so it is
    -- dropped; a group missing only the optional batch fields is kept.
    HAVING vaccine_concept_id IS NOT NULL OR vaccination_date IS NOT NULL
  ) d
  INNER JOIN person p      ON p.person_id = d.patient_id AND p.voided = 0
  -- Every lookup below is collapsed to AT MOST ONE ROW PER PERSON. The grain of
  -- this table is the dose, so an ordinary LEFT JOIN to person_name /
  -- patient_identifier / person_address / relationship would FAN OUT and
  -- duplicate the dose row: in live data a person routinely has more than one
  -- non-voided preferred person_name and more than one identifier. (The
  -- per-patient registers hide this because their MAX() pivot re-collapses the
  -- duplicates; here it would violate the obs_group_id primary key.)
  -- Concept ids of the FDS vaccines differ between tenants; the uuid does not.
  LEFT JOIN concept vc     ON vc.concept_id = d.vaccine_concept_id
  LEFT JOIN concept_name vcn
    ON vcn.concept_name_id = (SELECT cn2.concept_name_id FROM concept_name cn2
                              WHERE cn2.concept_id = d.vaccine_concept_id AND cn2.voided = 0
                                AND cn2.locale = ''en'' AND cn2.locale_preferred = 1
                              ORDER BY cn2.concept_name_id LIMIT 1)
  LEFT JOIN person_name pn
    ON pn.person_name_id = (SELECT pn2.person_name_id FROM person_name pn2
                            WHERE pn2.person_id = d.patient_id AND pn2.voided = 0
                            ORDER BY pn2.preferred DESC, pn2.person_name_id LIMIT 1)
  LEFT JOIN patient_identifier hid
    ON hid.patient_identifier_id = (SELECT hid2.patient_identifier_id FROM patient_identifier hid2
                                    WHERE hid2.patient_id = d.patient_id AND hid2.voided = 0
                                      AND hid2.identifier_type = ', IFNULL(id_type_mrn, 0), '
                                    ORDER BY hid2.preferred DESC, hid2.patient_identifier_id LIMIT 1)
  -- relationship 3 = the patient''s mother (person_a = mother, person_b = child)
  LEFT JOIN relationship rel
    ON rel.relationship_id = (SELECT rel2.relationship_id FROM relationship rel2
                              WHERE rel2.person_b = d.patient_id AND rel2.relationship = 3
                                AND rel2.voided = 0
                              ORDER BY rel2.relationship_id LIMIT 1)
  LEFT JOIN person_name mpn
    ON mpn.person_name_id = (SELECT mpn2.person_name_id FROM person_name mpn2
                             WHERE mpn2.person_id = rel.person_a AND mpn2.voided = 0
                             ORDER BY mpn2.preferred DESC, mpn2.person_name_id LIMIT 1)
  LEFT JOIN patient_identifier mhid
    ON mhid.patient_identifier_id = (SELECT mhid2.patient_identifier_id FROM patient_identifier mhid2
                                     WHERE mhid2.patient_id = rel.person_a AND mhid2.voided = 0
                                       AND mhid2.identifier_type = ', IFNULL(id_type_mrn, 0), '
                                     ORDER BY mhid2.preferred DESC, mhid2.patient_identifier_id LIMIT 1)
  LEFT JOIN person_address pa
    ON pa.person_address_id = (SELECT pa2.person_address_id FROM person_address pa2
                               WHERE pa2.person_id = d.patient_id AND pa2.voided = 0
                               ORDER BY pa2.preferred DESC, pa2.person_address_id LIMIT 1)');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _immform_affected_groups;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_immunization_form'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed immunization form", CONCAT("Time: ", NOW());
END
