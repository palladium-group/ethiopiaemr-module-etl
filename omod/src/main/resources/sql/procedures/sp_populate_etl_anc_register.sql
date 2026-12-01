CREATE PROCEDURE sp_populate_etl_anc_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source forms:
  --   * "Integrated Antenatal, Labor, Delivery, Newborn and post natal care
  --     card" (a5ff36ca-…), filled once per ANC contact;
  --   * "Present Pregnancy Follow-up Schedule of ANC Contacts" (672dca66-…).
  -- A contact is one ENCOUNTER carrying a contact-number obs, so the register
  -- is one row per (patient, contact).
  --
  -- Some register fields are saved under a different concept on each form.
  -- _anc_concept maps every source concept id to its register field, so the
  -- pivot below groups by field rather than by concept. Concepts missing from a
  -- tenant's dictionary simply have no mapping row.
  --
  -- The contact number is a coded answer. _anc_contact_answer maps each answer
  -- to 1..8: the card's "Visit number 1".."8 or more", and the
  -- Present Pregnancy form's contact schedule 12, 20, 26, 30, 34, 36, 38 and
  -- 40 weeks (the eight ANC contacts, in order).
  --
  -- Coded answers are written as the paper register's codes: test results
  -- R / NR (ND when the test was not done) for syphilis and hepatitis B, P / N
  -- for HIV and partner HIV, and the target population as A..I (the same
  -- legend as the family planning registers). Other coded fields keep the
  -- answer name (Yes / No).
  --
  -- Per-contact obs come from the contact's own encounter. Per-mother fields
  -- (lnmp, edd, and the HIV/counseling block) are denormalized onto every
  -- contact row via MAX(...) across the patient's encounters on the two ANC
  -- forms, so the report renderer can merge them per mother.
  --
  -- Paper-register column 28 (partner targeted population category) has no
  -- source field on either form and is written as NULL.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE f_anc_card   INT;  -- Integrated ANC card a5ff36ca-…
  DECLARE f_anc_sched  INT;  -- Present Pregnancy Follow-up Schedule of ANC Contacts 672dca66-…

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing ANC register", CONCAT("Time: ", NOW());

  SELECT form_id INTO f_anc_card  FROM form WHERE uuid = 'a5ff36ca-1062-43b7-8733-0f9fc68ab2a8' LIMIT 1;
  SELECT form_id INTO f_anc_sched FROM form WHERE uuid = '672dca66-2047-563c-b8cf-834bdfe8f4aa' LIMIT 1;

  -- concept id -> register field
  DROP TEMPORARY TABLE IF EXISTS _anc_concept;
  CREATE TEMPORARY TABLE _anc_concept (
    concept_id INT(11) NOT NULL PRIMARY KEY,
    field      VARCHAR(32) NOT NULL
  );

  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'contact_number' FROM concept WHERE uuid IN (
    '8fa7b579-bd65-4725-865d-b76224d4d9ec');
  -- per-contact fields
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'contact_date' FROM concept WHERE uuid IN (
    '917e1c9e-68d8-41c1-af94-75c0fb792f0f');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'ga_current' FROM concept WHERE uuid IN (
    '1438AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'ultrasound' FROM concept WHERE uuid IN (
    'daa2270a-2d64-5891-b1ba-bbbd5834218a');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'syphilis_result' FROM concept WHERE uuid IN (
    '904833fa-8391-4628-af7a-602ca44d6893');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'syphilis_tested' FROM concept WHERE uuid IN (
    '164801AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'syphilis_treated' FROM concept WHERE uuid IN (
    '159918AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hepb_tested' FROM concept WHERE uuid IN (
    '23deeb13-0761-5bae-ba73-855eae414d70');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hepb_result' FROM concept WHERE uuid IN (
    '2273174b-6081-7902-2456-789123abcd32');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hepb_treatment' FROM concept WHERE uuid IN (
    '5cf7fb99-43f7-591a-82b6-ae74c56a2aed');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hepb_prophylaxis' FROM concept WHERE uuid IN (
    'fda06320-98c0-4101-a9b2-ef12fb4d3ba5');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'td' FROM concept WHERE uuid IN (
    'f6a7b8c9-d0e1-4f2a-3b45-c6d7e8f9a0b1');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'td_dose_number' FROM concept WHERE uuid IN (
    'e6f78901-9012-4d34-ef56-a78901234567');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'ifa' FROM concept WHERE uuid IN (
    'e4f5a6b7-c8d9-4e0f-1a23-b4c5d6e7f8a9');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'deworming' FROM concept WHERE uuid IN (
    '159922AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '79048ae7-ef66-4126-9b32-5b6846ebe0c4');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'muac' FROM concept WHERE uuid IN (
    'aae2be11-0e07-497d-8e7c-a5b74fbd7cb0');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'next_appt' FROM concept WHERE uuid IN (
    '5096AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '7d0e2444-5413-4995-aa25-a325fab0b34b');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'action_taken' FROM concept WHERE uuid IN (
    '164378AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'remark' FROM concept WHERE uuid IN (
    'd3b5c439-e7ac-4e20-9b7c-ab5057a309ef');
  -- per-mother fields
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'lnmp' FROM concept WHERE uuid IN (
    'af229755-0bee-4bb8-975a-7bacd689e388');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'edd' FROM concept WHERE uuid IN (
    '5596AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hiv_accepted' FROM concept WHERE uuid IN (
    'd9e0f1a2-b3c4-4d5e-af67-8b9c0d1e2f3a');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hiv_result' FROM concept WHERE uuid IN (
    'e16fa844-c5bf-4a85-9e01-d9a2b1b7528d', 'a90ebc9e-53b4-4a31-bf19-c5e474efe62d');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'target_pop_cat' FROM concept WHERE uuid IN (
    'b4222c91-c99a-420b-bfe6-b0719cd93c0a');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'hiv_posttest_counsel' FROM concept WHERE uuid IN (
    '159382AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'linked_pmtct' FROM concept WHERE uuid IN (
    '163532AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'known_pos_from_art' FROM concept WHERE uuid IN (
    '49e5c7c4-0d2a-5de0-b99d-d540c17eb823');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'partner_hiv_accepted' FROM concept WHERE uuid IN (
    '92c498f6-db8c-59df-898a-b16453a06077');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'partner_hiv_result' FROM concept WHERE uuid IN (
    '02b29c2c-3635-4e09-9a52-0a06efcc11da');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'partner_linked_art' FROM concept WHERE uuid IN (
    '414e43fc-c49d-5837-bdb9-ba2521f3b825');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'counsel_danger' FROM concept WHERE uuid IN (
    '161050AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'counsel_nutrition' FROM concept WHERE uuid IN (
    '2622ae78-abc0-4c02-a11e-cb7008cd9258');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'counsel_ecd' FROM concept WHERE uuid IN (
    '72212441-ebde-5ea1-a98f-024341e91244');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'counsel_infant_feed' FROM concept WHERE uuid IN (
    '161651AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '933b4fc7-a04a-4be1-9307-405ff8da4e5c');
  INSERT IGNORE INTO _anc_concept SELECT concept_id, 'counsel_fp' FROM concept WHERE uuid IN (
    '1859203c-8293-0123-4567-890123abcd15');

  -- Guard: the contact-number concept anchors the incremental detection and
  -- the per-contact rows. If it is not in the dictionary every step below
  -- would silently process zero rows, so _anc_concept is dropped and the run
  -- is logged as failed.
  IF NOT EXISTS (SELECT 1 FROM _anc_concept WHERE field = 'contact_number') THEN
    DROP TEMPORARY TABLE IF EXISTS _anc_concept;
    CALL sp_etl_log_not_loaded('etl_anc_register', 'failed', 'concept uuid 8fa7b579-bd65-4725-865d-b76224d4d9ec (ANC contact number) not found in concept table');
    LEAVE proc;
  END IF;

  -- contact-number answer -> 1..8
  DROP TEMPORARY TABLE IF EXISTS _anc_contact_answer;
  CREATE TEMPORARY TABLE _anc_contact_answer (
    answer_id      INT(11) NOT NULL PRIMARY KEY,
    contact_number INT(11) NOT NULL
  );
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 1 FROM concept WHERE uuid IN (
    'c0d1e2f3-a4b5-4c6d-7e89-f0a1b2c3d4e5', '25955088-40c8-4613-a9a2-e9ab0ed645e0');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 2 FROM concept WHERE uuid IN (
    'd1e2f3a4-b5c6-4d7e-8f90-a1b2c3d4e5f6', '9ac956dc-a8bf-4036-a226-f0365b808dd7');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 3 FROM concept WHERE uuid IN (
    'e2f3a4b5-c6d7-4e8f-9a01-b2c3d4e5f6a7', 'eec3fb54-75bf-43c9-8cbc-cf47940ff02b');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 4 FROM concept WHERE uuid IN (
    'f3a4b5c6-d7e8-4f9a-0b12-c3d4e5f6a7b8', '16f34666-e310-433a-88c3-494a5b90da65');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 5 FROM concept WHERE uuid IN (
    'a4b5c6d7-e8f9-4a0b-1c23-d4e5f6a7b8c9', 'f7406413-ba58-4831-8f65-e5e8e95a5659');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 6 FROM concept WHERE uuid IN (
    'b5c6d7e8-f9a0-4b1c-2d34-e5f6a7b8c9d0', 'd7882b38-e6b5-44ae-8ded-fb255139d6df');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 7 FROM concept WHERE uuid IN (
    'c6d7e8f9-a0b1-4c2d-3e45-f6a7b8c9d0e1', '1659a251-44b6-48d7-b466-53378972a70d');
  INSERT IGNORE INTO _anc_contact_answer SELECT concept_id, 8 FROM concept WHERE uuid IN (
    'e8f9a0b1-c2d3-4e4f-5a67-b8c9d0e1f2a3', 'a4bff9cc-d11d-44de-9bc1-cf8b41fb0341');

  -- Affected patients: anyone whose contact-number obs changed since
  -- last_sync. The register rows are rebuilt in full for each affected
  -- patient, so editing one contact recomputes the whole mother.
  DROP TEMPORARY TABLE IF EXISTS _anc_affected_patients;
  CREATE TEMPORARY TABLE _anc_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _anc_affected_patients (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  INNER JOIN _anc_concept k ON k.concept_id = o.concept_id AND k.field = 'contact_number'
  WHERE (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         -- obs has no date_changed column (obs are immutable: an edit voids the
         -- old row and inserts a new one), so date_created + date_voided suffice.
         OR o.date_voided   >= last_sync);

  -- Remove existing rows for affected patients so the rebuild below is full
  -- (avoids stale/partial contact rows when a single contact is edited).
  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_anc_register r ',
                  'INNER JOIN _anc_affected_patients a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-mother fields collapsed to one row per patient; joined onto every
  -- contact row below.
  DROP TEMPORARY TABLE IF EXISTS _anc_mother;
  CREATE TEMPORARY TABLE _anc_mother (
    patient_id INT(11) PRIMARY KEY,
    lnmp DATE, edd DATE,
    hiv_accepted VARCHAR(10), hiv_result VARCHAR(20), target_pop_cat VARCHAR(50),
    hiv_posttest_counsel VARCHAR(10), linked_pmtct VARCHAR(10), known_pos_from_art VARCHAR(10),
    partner_hiv_accepted VARCHAR(10), partner_hiv_result VARCHAR(20), partner_linked_art VARCHAR(10),
    counsel_danger VARCHAR(10), counsel_nutrition VARCHAR(10), counsel_ecd VARCHAR(10),
    counsel_infant_feed VARCHAR(10), counsel_fp VARCHAR(10)
  );

  -- One join to concept_name resolves the coded answer for whichever concept
  -- this obs row carries (each obs row has a single value_coded), so a single
  -- alias cn is reused across all the MAX(IF(...)) expressions below.
  INSERT INTO _anc_mother
  SELECT
    e.patient_id,
    MAX(IF(k.field = 'lnmp',                 fn_local_date(o.value_datetime), NULL)),
    MAX(IF(k.field = 'edd',                  fn_local_date(o.value_datetime), NULL)),
    MAX(IF(k.field = 'hiv_accepted',         cn.name, NULL)),
    MAX(IF(k.field = 'hiv_result',           CASE WHEN ac.uuid IN ('1228AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'P' WHEN ac.uuid IN ('1229AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'N' END, NULL)),
    MAX(IF(k.field = 'target_pop_cat',
      CASE ac.uuid
        WHEN '160579AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'A'
        WHEN '162198AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'B'
        WHEN '9ace0312-2200-40c3-ac68-93f48c132988' THEN 'C'
        WHEN '162277AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'D'
        WHEN '9647586e-1081-901m-6345-7ef89abcdef0' THEN 'E'
        WHEN '0758697f-2192-012n-7456-8ef9abcdef01' THEN 'F'
        WHEN 'a1c83cfe-bc4d-4b81-b7b1-a594d43aa4c1' THEN 'G'
        WHEN '9a1b3c4d-6e8f-7890-1234-567890123f0a' THEN 'H'
        WHEN '166430AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'I'
      END, NULL)),
    MAX(IF(k.field = 'hiv_posttest_counsel', cn.name, NULL)),
    MAX(IF(k.field = 'linked_pmtct',         cn.name, NULL)),
    MAX(IF(k.field = 'known_pos_from_art',   cn.name, NULL)),
    MAX(IF(k.field = 'partner_hiv_accepted', cn.name, NULL)),
    MAX(IF(k.field = 'partner_hiv_result',   CASE WHEN ac.uuid IN ('1228AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'P' WHEN ac.uuid IN ('1229AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA', '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA') THEN 'N' END, NULL)),
    MAX(IF(k.field = 'partner_linked_art',   cn.name, NULL)),
    MAX(IF(k.field = 'counsel_danger',       cn.name, NULL)),
    MAX(IF(k.field = 'counsel_nutrition',    cn.name, NULL)),
    MAX(IF(k.field = 'counsel_ecd',          cn.name, NULL)),
    MAX(IF(k.field = 'counsel_infant_feed',  cn.name, NULL)),
    MAX(IF(k.field = 'counsel_fp',           cn.name, NULL))
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
  INNER JOIN _anc_concept k ON k.concept_id = o.concept_id
  LEFT JOIN concept ac ON ac.concept_id = o.value_coded
  LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = 'en' AND cn.concept_name_type = 'FULLY_SPECIFIED'
  WHERE e.voided = 0
    AND e.form_id IN (f_anc_card, f_anc_sched)
    AND e.patient_id IN (SELECT patient_id FROM _anc_affected_patients)
  GROUP BY e.patient_id;

  -- Per-contact rebuild. One row per (patient, encounter) that carries a
  -- contact number. The INSERT is wrapped in dynamic SQL only to template the
  -- ETL target schema. Literal single quotes inside are doubled ('') for CONCAT.
  -- INSERT ... SELECT wrapped in a derived table (new_row) so the ON DUPLICATE
  -- KEY UPDATE clause can reference incoming values without VALUES(), which is
  -- deprecated in MySQL 8.0.20+.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_anc_register (
    patient_id, contact_number, encounter_id, uuid,
    mother_name, mrn, age, kebele, woreda,
    lnmp, edd,
    contact_date, ga_weeks, ultrasound_within_24w,
    syphilis_result, syphilis_treated, hepb_result,
    hepb_treatment, hepb_prophylaxis, td_dose, ifa_tabs, deworming, muac,
    hiv_accepted, hiv_result, target_pop_cat, hiv_posttest_counsel,
    linked_pmtct, known_pos_from_art,
    partner_hiv_accepted, partner_hiv_result, partner_target_pop, partner_linked_art,
    counsel_danger, counsel_nutrition, counsel_ecd, counsel_infant_feed, counsel_fp,
    remarks, date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      c.patient_id,
      c.contact_number,
      c.encounter_id,
      e.uuid,
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS mother_name,
      hid.identifier                                                        AS mrn,
      TIMESTAMPDIFF(YEAR, p.birthdate, c.contact_date)                      AS age,
      pa.address5                                                           AS kebele,
      pa.address4                                                           AS woreda,
      m.lnmp, m.edd,
      c.contact_date, c.ga_weeks, c.ultrasound_within_24w,
      c.syphilis_result, c.syphilis_treated, c.hepb_result,
      c.hepb_treatment, c.hepb_prophylaxis,
      c.td_dose, c.ifa_tabs, c.deworming, c.muac,
      m.hiv_accepted, m.hiv_result, m.target_pop_cat,
      m.hiv_posttest_counsel, m.linked_pmtct, m.known_pos_from_art,
      m.partner_hiv_accepted, m.partner_hiv_result,
      NULL AS partner_target_pop,                  -- col 28: no source
      m.partner_linked_art,
      m.counsel_danger, m.counsel_nutrition, m.counsel_ecd,
      m.counsel_infant_feed, m.counsel_fp,
      c.remarks,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.patient_id,
        e.encounter_id,
        MAX(IF(k.field = ''contact_number'', ca.contact_number, NULL)) AS contact_number,
        COALESCE(MAX(IF(k.field = ''contact_date'', fn_local_date(o.value_datetime), NULL)),
                 fn_local_date(e.encounter_datetime))                 AS contact_date,
        MAX(IF(k.field = ''ga_current'', FLOOR(o.value_numeric), NULL)) AS ga_weeks,
        MAX(IF(k.field = ''ultrasound'',       cn.name, NULL)) AS ultrasound_within_24w,
        COALESCE(MAX(IF(k.field = ''syphilis_result'', CASE WHEN ac.uuid IN (''1228AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'', ''703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') THEN ''R'' WHEN ac.uuid IN (''1229AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'', ''664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') THEN ''NR'' END, NULL)),
                 IF(MAX(k.field = ''syphilis_tested'' AND ac.uuid = ''1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') = 1, ''ND'', NULL)) AS syphilis_result,
        MAX(IF(k.field = ''syphilis_treated'', cn.name, NULL)) AS syphilis_treated,
        COALESCE(MAX(IF(k.field = ''hepb_result'', CASE WHEN ac.uuid IN (''1228AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'', ''703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') THEN ''R'' WHEN ac.uuid IN (''1229AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'', ''664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') THEN ''NR'' END, NULL)),
                 IF(MAX(k.field = ''hepb_tested'' AND ac.uuid = ''1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'') = 1, ''ND'', NULL)) AS hepb_result,
        MAX(IF(k.field = ''hepb_treatment'',   cn.name, NULL)) AS hepb_treatment,
        MAX(IF(k.field = ''hepb_prophylaxis'', cn.name, NULL)) AS hepb_prophylaxis,
        -- the dose number when recorded, else the Td answer
        COALESCE(CAST(MAX(IF(k.field = ''td_dose_number'', FLOOR(o.value_numeric), NULL)) AS CHAR),
                 MAX(IF(k.field = ''td'', cn.name, NULL)))     AS td_dose,
        MAX(IF(k.field = ''ifa'',              cn.name, NULL)) AS ifa_tabs,
        MAX(IF(k.field = ''deworming'',        cn.name, NULL)) AS deworming,
        MAX(IF(k.field = ''muac'',             o.value_numeric, NULL)) AS muac,
        LEFT(TRIM(CONCAT_WS('' '',
          MAX(IF(k.field = ''next_appt'',    fn_gc_to_ec_date(fn_local_date(o.value_datetime)), NULL)),
          MAX(IF(k.field = ''action_taken'', o.value_text, NULL)),
          MAX(IF(k.field = ''remark'',       o.value_text, NULL))
        )), 255) AS remarks
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      INNER JOIN _anc_concept k ON k.concept_id = o.concept_id
      LEFT JOIN _anc_contact_answer ca ON ca.answer_id = o.value_coded
      LEFT JOIN concept ac ON ac.concept_id = o.value_coded
      LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = ''en'' AND cn.concept_name_type = ''FULLY_SPECIFIED''
      WHERE e.voided = 0
        AND e.patient_id IN (SELECT patient_id FROM _anc_affected_patients)
      GROUP BY e.patient_id, e.encounter_id
      HAVING contact_number IS NOT NULL
    ) c
    INNER JOIN encounter e ON e.encounter_id = c.encounter_id
    LEFT JOIN _anc_mother m  ON m.patient_id = c.patient_id
    INNER JOIN person p      ON p.person_id = c.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = c.patient_id AND pn.voided = 0 AND pn.preferred = 1
    LEFT JOIN patient_identifier hid
      ON hid.patient_id = c.patient_id AND hid.voided = 0
      AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
    LEFT JOIN person_address pa
      ON pa.person_id = c.patient_id AND pa.voided = 0 AND pa.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    encounter_id         = new_row.encounter_id,
    uuid                 = new_row.uuid,
    mother_name          = new_row.mother_name,
    mrn                  = new_row.mrn,
    age                  = new_row.age,
    kebele               = new_row.kebele,
    woreda               = new_row.woreda,
    lnmp                 = new_row.lnmp,
    edd                  = new_row.edd,
    contact_date         = new_row.contact_date,
    ga_weeks             = new_row.ga_weeks,
    ultrasound_within_24w= new_row.ultrasound_within_24w,
    syphilis_result      = new_row.syphilis_result,
    syphilis_treated     = new_row.syphilis_treated,
    hepb_result          = new_row.hepb_result,
    hepb_treatment       = new_row.hepb_treatment,
    hepb_prophylaxis     = new_row.hepb_prophylaxis,
    td_dose              = new_row.td_dose,
    ifa_tabs             = new_row.ifa_tabs,
    deworming            = new_row.deworming,
    muac                 = new_row.muac,
    hiv_accepted         = new_row.hiv_accepted,
    hiv_result           = new_row.hiv_result,
    target_pop_cat       = new_row.target_pop_cat,
    hiv_posttest_counsel = new_row.hiv_posttest_counsel,
    linked_pmtct         = new_row.linked_pmtct,
    known_pos_from_art   = new_row.known_pos_from_art,
    partner_hiv_accepted = new_row.partner_hiv_accepted,
    partner_hiv_result   = new_row.partner_hiv_result,
    partner_linked_art   = new_row.partner_linked_art,
    counsel_danger       = new_row.counsel_danger,
    counsel_nutrition    = new_row.counsel_nutrition,
    counsel_ecd          = new_row.counsel_ecd,
    counsel_infant_feed  = new_row.counsel_infant_feed,
    counsel_fp           = new_row.counsel_fp,
    remarks              = new_row.remarks,
    date_created         = new_row.date_created,
    date_last_modified   = new_row.date_last_modified,
    voided               = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _anc_affected_patients;
  DROP TEMPORARY TABLE IF EXISTS _anc_mother;
  DROP TEMPORARY TABLE IF EXISTS _anc_concept;
  DROP TEMPORARY TABLE IF EXISTS _anc_contact_answer;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_anc_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed ANC register", CONCAT("Time: ", NOW());
END
