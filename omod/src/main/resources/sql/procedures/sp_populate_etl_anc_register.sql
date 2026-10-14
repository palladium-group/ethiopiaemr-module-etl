CREATE PROCEDURE sp_populate_etl_anc_register(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Integrated Antenatal, Labor, Delivery, Newborn and post natal
  -- care card". The form models 8 ANC contacts as separate sections that REUSE
  -- the same concept IDs, so a contact is one ENCOUNTER carrying the Contact/
  -- Visit Number obs (concept uuid b9c0d1e2-f3a4-4b5c-6d78-e9f0a1b2c3d4 = 1..8).
  -- The register is therefore one row per (patient, contact).
  --
  -- Concepts are resolved from uuid -> concept_id at runtime (the form stores
  -- some concepts as uuids and some as CIEL mappings; resolving by uuid avoids
  -- hardcoding numeric ids that may differ per tenant dictionary).
  --
  -- Per-contact obs come from the contact's own encounter. Per-mother fields
  -- (lnmp, edd, and the page-2 HIV/counseling block) are recorded once and are
  -- denormalized onto every contact row via MAX(IF(...)) across all the
  -- patient's ANC encounters, so the report renderer can merge them per mother.
  --
  -- Paper-register columns 14,15,17,22,24,25,27,28,29,32 have no clean source
  -- field on the current form and are written as NULL (see sp_init_etl).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  -- concept ids resolved from form uuids
  DECLARE c_contact_num   INT;  -- Contact/Visit Number (per-contact discriminator).
                                -- Stored as a CODED answer ("Visit number 1".."Visit number 8 or more"),
                                -- NOT value_numeric; the trailing integer of the answer name is
                                -- parsed out below to yield the 1..8 contact number.
  DECLARE c_visit_date    INT;  -- Date of Visit            160753
  DECLARE c_ga_weeks      INT;  -- Gestational Age (Wks)    163166
  DECLARE c_ultrasound    INT;  -- Is Ultrasound Done?      166806
  DECLARE c_syph_result   INT;  -- Rapid Syphilis Result    163626
  DECLARE c_syph_treated  INT;  -- Syphilis Treated         160733
  DECLARE c_hbsag         INT;  -- HBsAg Coded
  DECLARE c_td            INT;  -- TD Vaccination
  DECLARE c_deworming     INT;  -- Deworming provided
  DECLARE c_muac          INT;  -- MUAC                     1343
  DECLARE c_next_appt     INT;  -- Next Appointment Date    5096
  DECLARE c_action_taken  INT;  -- Action Taken             164378
  DECLARE c_lnmp          INT;  -- LMNP Date                166079
  DECLARE c_edd           INT;  -- EDD                      5596
  DECLARE c_hiv_accepted  INT;  -- HIV Test Accepted
  DECLARE c_hiv_result    INT;  -- HIV Test Result          1169
  DECLARE c_posttest      INT;  -- HIV Received w/ Post Test Counselling 159382
  DECLARE c_partner_test  INT;  -- Partner HIV Tested?      161557
  DECLARE c_counsel_dgr   INT;  -- Danger Signs Advised     161050
  DECLARE c_counsel_nutr  INT;  -- Counseled: Nutrition     1380
  DECLARE c_counsel_feed  INT;  -- Counseled: Breast Feeding
  DECLARE c_counsel_fp    INT;  -- Counseled: Family Planning 1382

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing ANC register", CONCAT("Time: ", NOW());

  SELECT concept_id INTO c_contact_num  FROM concept WHERE uuid = 'b9c0d1e2-f3a4-4b5c-6d78-e9f0a1b2c3d4' LIMIT 1;
  -- Guard: c_contact_num is the anchor for all incremental detection and the
  -- HAVING filter. If its UUID is absent from the dictionary every subsequent
  -- step silently processes zero rows, so we fail fast here.
  IF c_contact_num IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_anc_register: concept uuid b9c0d1e2-f3a4-4b5c-6d78-e9f0a1b2c3d4 (Contact/Visit Number) not found in concept table';
  END IF;

  SELECT concept_id INTO c_visit_date   FROM concept WHERE uuid = '160753AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_ga_weeks     FROM concept WHERE uuid = '163166AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_ultrasound   FROM concept WHERE uuid = '166806AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_syph_result  FROM concept WHERE uuid = '163626AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_syph_treated FROM concept WHERE uuid = '160733AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hbsag        FROM concept WHERE uuid = '0db294ca-202b-4041-9e8a-97ba43b49fa4' LIMIT 1;
  SELECT concept_id INTO c_td           FROM concept WHERE uuid = 'f6a7b8c9-d0e1-4f2a-3b45-c6d7e8f9a0b1' LIMIT 1;
  SELECT concept_id INTO c_deworming    FROM concept WHERE uuid = 'a7b8c9d0-e1f2-4a3b-4c56-d7e8f9a0b1c2' LIMIT 1;
  SELECT concept_id INTO c_muac         FROM concept WHERE uuid = '1343AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_next_appt    FROM concept WHERE uuid = '5096AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_action_taken FROM concept WHERE uuid = '164378AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_lnmp         FROM concept WHERE uuid = '166079AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_edd          FROM concept WHERE uuid = '5596AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_accepted FROM concept WHERE uuid = 'd9e0f1a2-b3c4-4d5e-af67-8b9c0d1e2f3a' LIMIT 1;
  SELECT concept_id INTO c_hiv_result   FROM concept WHERE uuid = '1169AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_posttest     FROM concept WHERE uuid = '159382AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_partner_test FROM concept WHERE uuid = '161557AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_counsel_dgr  FROM concept WHERE uuid = '161050AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_counsel_nutr FROM concept WHERE uuid = '1380AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_counsel_feed FROM concept WHERE uuid = '10a6f4ab-3be3-45d5-aa85-680b5dc4186e' LIMIT 1;
  SELECT concept_id INTO c_counsel_fp   FROM concept WHERE uuid = '1382AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Affected patients: anyone whose ANC obs (anchored on the contact-number
  -- concept) changed since last_sync. The register row is rebuilt in full for
  -- each affected patient, so editing one contact recomputes the whole mother.
  DROP TEMPORARY TABLE IF EXISTS _anc_affected_patients;
  CREATE TEMPORARY TABLE _anc_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _anc_affected_patients (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE o.concept_id = c_contact_num
    AND (last_sync IS NULL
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

  -- Per-mother fields (lnmp/edd + HIV/counseling block) collapsed to one row
  -- per patient; joined onto every contact row below. Concept ids are inlined
  -- into the dynamic SQL via CONCAT since the statement is templated for the
  -- ETL schema name only.
  DROP TEMPORARY TABLE IF EXISTS _anc_mother;
  CREATE TEMPORARY TABLE _anc_mother (
    patient_id INT(11) PRIMARY KEY,
    lnmp DATE, edd DATE,
    hiv_accepted VARCHAR(10), hiv_result VARCHAR(20), hiv_posttest_counsel VARCHAR(10),
    partner_hiv_accepted VARCHAR(10),
    counsel_danger VARCHAR(10), counsel_nutrition VARCHAR(10),
    counsel_infant_feed VARCHAR(10), counsel_fp VARCHAR(10)
  );

  -- One join to concept_name resolves the coded answer for whichever concept
  -- this obs row carries (each obs row has a single value_coded), so a single
  -- alias cn is reused across all the MAX(IF(...)) expressions below.
  INSERT INTO _anc_mother
  SELECT
    e.patient_id,
    MAX(IF(o.concept_id = c_lnmp,         fn_local_date(o.value_datetime), NULL)),
    MAX(IF(o.concept_id = c_edd,          fn_local_date(o.value_datetime), NULL)),
    MAX(IF(o.concept_id = c_hiv_accepted, cn.name,                NULL)),
    MAX(IF(o.concept_id = c_hiv_result,   cn.name,                NULL)),
    MAX(IF(o.concept_id = c_posttest,     cn.name,                NULL)),
    MAX(IF(o.concept_id = c_partner_test, cn.name,                NULL)),
    MAX(IF(o.concept_id = c_counsel_dgr,  cn.name,                NULL)),
    MAX(IF(o.concept_id = c_counsel_nutr, cn.name,                NULL)),
    MAX(IF(o.concept_id = c_counsel_feed, cn.name,                NULL)),
    MAX(IF(o.concept_id = c_counsel_fp,   cn.name,                NULL))
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
  LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = 'en' AND cn.concept_name_type = 'FULLY_SPECIFIED'
  WHERE e.voided = 0
    AND e.patient_id IN (SELECT patient_id FROM _anc_affected_patients)
    AND o.concept_id IN (c_lnmp, c_edd, c_hiv_accepted, c_hiv_result, c_posttest,
                         c_partner_test, c_counsel_dgr, c_counsel_nutr,
                         c_counsel_feed, c_counsel_fp)
  GROUP BY e.patient_id;

  -- Per-contact rebuild. One row per (patient, encounter) that carries a
  -- contact number. The INSERT is wrapped in dynamic SQL only to template the
  -- ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT.
  -- INSERT ... SELECT wrapped in a derived table (new_row) so the ON DUPLICATE
  -- KEY UPDATE clause can reference incoming values without VALUES(), which is
  -- deprecated in MySQL 8.0.20+. The row alias syntax only works with INSERT
  -- ... VALUES; for INSERT ... SELECT the equivalent is a derived-table alias.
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
      NULL AS hepb_treatment,                      -- col 14: no source
      NULL AS hepb_prophylaxis,                    -- col 15: no source
      c.td_dose,
      NULL AS ifa_tabs,                            -- col 17: no source
      c.deworming, c.muac,
      m.hiv_accepted, m.hiv_result,
      NULL AS target_pop_cat,                      -- col 22: no source
      m.hiv_posttest_counsel,
      NULL AS linked_pmtct,                        -- col 24: no source
      NULL AS known_pos_from_art,                  -- col 25: no source
      m.partner_hiv_accepted,
      NULL AS partner_hiv_result,                  -- col 27: no source
      NULL AS partner_target_pop,                  -- col 28: no source
      NULL AS partner_linked_art,                  -- col 29: no source
      m.counsel_danger, m.counsel_nutrition,
      NULL AS counsel_ecd,                         -- col 32: no source
      m.counsel_infant_feed, m.counsel_fp,
      c.remarks,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.patient_id,
        e.encounter_id,
        CAST(MAX(IF(o.concept_id = ', c_contact_num,  ', REGEXP_SUBSTR(cn.name, ''[0-9]+''), NULL)) AS UNSIGNED) AS contact_number,
        MAX(IF(o.concept_id = ', c_visit_date,   ', fn_local_date(o.value_datetime), NULL)) AS contact_date,
        MAX(IF(o.concept_id = ', c_ga_weeks,     ', o.value_numeric,        NULL)) AS ga_weeks,
        MAX(IF(o.concept_id = ', c_ultrasound,   ', cn.name,                NULL)) AS ultrasound_within_24w,
        MAX(IF(o.concept_id = ', c_syph_result,  ', cn.name,                NULL)) AS syphilis_result,
        MAX(IF(o.concept_id = ', c_syph_treated, ', cn.name,                NULL)) AS syphilis_treated,
        MAX(IF(o.concept_id = ', c_hbsag,        ', cn.name,                NULL)) AS hepb_result,
        MAX(IF(o.concept_id = ', c_td,           ', cn.name,                NULL)) AS td_dose,
        MAX(IF(o.concept_id = ', c_deworming,    ', cn.name,                NULL)) AS deworming,
        MAX(IF(o.concept_id = ', c_muac,         ', o.value_numeric,        NULL)) AS muac,
        TRIM(CONCAT_WS('' '',
          MAX(IF(o.concept_id = ', c_next_appt,    ', fn_gc_to_ec_date(fn_local_date(o.value_datetime)), NULL)),
          MAX(IF(o.concept_id = ', c_action_taken, ', o.value_text, NULL))
        )) AS remarks
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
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
    td_dose              = new_row.td_dose,
    deworming            = new_row.deworming,
    muac                 = new_row.muac,
    hiv_accepted         = new_row.hiv_accepted,
    hiv_result           = new_row.hiv_result,
    hiv_posttest_counsel = new_row.hiv_posttest_counsel,
    partner_hiv_accepted = new_row.partner_hiv_accepted,
    counsel_danger       = new_row.counsel_danger,
    counsel_nutrition    = new_row.counsel_nutrition,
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

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_anc_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed ANC register", CONCAT("Time: ", NOW());
END
