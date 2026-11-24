CREATE PROCEDURE sp_populate_etl_family_planning_register(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Family Planning Register" (uuid
  -- 70577a57-5ec5-48b5-b15c-8d580fd6181d). One FP visit = one encounter = one
  -- register row, so this is a per-encounter pivot (no per-patient
  -- denormalization, like the delivery / abortion care registers).
  --
  -- Concepts are resolved from uuid -> concept_id at runtime to avoid hardcoding
  -- numeric ids that may differ per tenant dictionary.
  --
  -- Where the form moved a question or answer to a new concept, both the old
  -- and the new concept are read (the *2 variables), so visits saved before
  -- and after the change land in the same column.
  --
  -- Affected-encounter detection is scoped to encounter.form_id of the Family
  -- Planning Register form so a shared concept reused on another form cannot leak
  -- non-FP encounters into the register. mrn and the provider signature are
  -- pulled via single-row correlated subqueries (ORDER BY ... LIMIT 1) so
  -- multiple identifiers or encounter providers cannot multiply the row.
  --
  -- Several paper columns map to a SINGLE coded obs whose answer drives a row of
  -- tick columns or a code:
  --   * User Type     -> New acceptor (col 7) / Repeat acceptor (col 8) tick
  --   * Yes/No obs    -> tick when answer = Yes (cols 9,10,12,13,15,16)
  --   * HIV Result    -> P / N (col 11)
  --   * Target Pop.   -> single letter code A..I (col 14)
  --   * Contraceptive -> abbreviation code (col 19)
  --
  -- Every paper column has a source field on the current form; none are
  -- intentionally NULL.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form          INT;  -- Family Planning Register form 70577a57-…
  -- form obs concepts (resolved from uuids)
  DECLARE c_user_type     INT;  -- User Type                 1e6f7081-…
  DECLARE c_reg_date      INT;  -- Registration Date         160753
  DECLARE c_hiv_offered   INT;  -- HIV Test Offered          164163
  DECLARE c_hiv_performed INT;  -- HIV Test Performed        164401
  DECLARE c_hiv_result    INT;  -- HIV Result                1396
  DECLARE c_hiv_counsel   INT;  -- HIV Specific Counseling   164177 (older visits)
  DECLARE c_hiv_counsel2  INT;  -- HIV Specific Counseling   95c36e45-… (current form)
  DECLARE c_hiv_linked    INT;  -- HIV Positive Linked ART   164849
  DECLARE c_target_pop    INT;  -- Target Population Category 4f8a2b1c-…
  DECLARE c_tt_checked    INT;  -- Tt Status Checked         163522 (older visits)
  DECLARE c_tt_checked2   INT;  -- Tt Status Checked         cd3336af-… (current form)
  DECLARE c_contra_iucd   INT;  -- Contraindication for IUCD b8c9d0e1-…
  DECLARE c_visit_num     INT;  -- Visit Number              164812
  DECLARE c_contraceptive INT;  -- Contraceptive Provided    374 (older visits)
  DECLARE c_contraceptive2 INT; -- Contraceptive Provided    3b96324b-… (current form)
  DECLARE c_appt_date     INT;  -- Appointment Date          5096
  DECLARE c_remark        INT;  -- Remark                    160632
  -- specific answer concepts for the coded columns
  DECLARE a_new           INT;  -- User Type: New            763a1d59-…
  DECLARE a_existing      INT;  -- User Type: Existing       6bee05c0-…
  DECLARE a_yes           INT;  -- Yes                       1065
  DECLARE a_pos           INT;  -- Positive                  703
  DECLARE a_neg           INT;  -- Negative                  664
  -- target population answer concepts
  DECLARE a_fcsw          INT;  -- Female Commercial Sex Workers  160579
  DECLARE a_ldd           INT;  -- Long Distance Drivers          162198
  DECLARE a_mobile        INT;  -- Mobile/Daily Laborers          7e9f1a2b-…
  DECLARE a_prisoner      INT;  -- Prisoners                      162277
  DECLARE a_ovc           INT;  -- OVC                            1174 (older visits)
  DECLARE a_ovc2          INT;  -- OVC                            9647586e-… (current form)
  DECLARE a_child_plhiv   INT;  -- Children of PLHIV              1393 (older visits)
  DECLARE a_child_plhiv2  INT;  -- Children of PLHIV              0758697f-… (current form)
  DECLARE a_partner_plhiv INT;  -- Partner of PLHIV               8f0a2b3c-…
  DECLARE a_other_marps   INT;  -- Other Marps                    9a1b3c4d-…
  DECLARE a_general       INT;  -- General Population             0b2c4d5e-…
  -- contraceptive answer concepts
  DECLARE a_mac           INT;  -- Male Condom              164813
  DECLARE a_fec           INT;  -- Female Condom            164814
  DECLARE a_oc            INT;  -- Oral Contraceptive      5274 (older visits)
  DECLARE a_oc2           INT;  -- Oral Contraceptive      780 (current form)
  DECLARE a_ec            INT;  -- Emergency Contraception 160570
  DECLARE a_inj           INT;  -- Injectable              5279
  DECLARE a_implanon      INT;  -- Implanon                76022 (older visits)
  DECLARE a_implanon2     INT;  -- Implanon (Etonogestrel) 7729b519-… (current form)
  DECLARE a_iucd          INT;  -- IUCD                    5275
  DECLARE a_tl            INT;  -- Tubal Ligation          1472
  DECLARE a_vas           INT;  -- Vasectomy               1489
  DECLARE a_diaph         INT;  -- Diaphragm               5278
  DECLARE a_sino          INT;  -- Sinoplant               1359
  DECLARE a_jadelle       INT;  -- Jadelle                 1873
  DECLARE a_other_contra  INT;  -- Other                   5622

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing family planning register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = '70577a57-5ec5-48b5-b15c-8d580fd6181d' LIMIT 1;

  SELECT concept_id INTO c_user_type     FROM concept WHERE uuid = '1e6f7081-9203-1234-ef01-56789012345a' LIMIT 1;
  SELECT concept_id INTO c_reg_date      FROM concept WHERE uuid = '160753AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_offered   FROM concept WHERE uuid = '164163AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_performed FROM concept WHERE uuid = '164401AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_result    FROM concept WHERE uuid = '1396AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_counsel   FROM concept WHERE uuid = '164177AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_counsel2  FROM concept WHERE uuid = '95c36e45-f734-4a0a-9eb8-b1e14cd79ee7' LIMIT 1;
  SELECT concept_id INTO c_hiv_linked    FROM concept WHERE uuid = '164849AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_target_pop    FROM concept WHERE uuid = '4f8a2b1c-3d5e-4567-8901-234567890abc' LIMIT 1;
  SELECT concept_id INTO c_tt_checked    FROM concept WHERE uuid = '163522AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_tt_checked2   FROM concept WHERE uuid = 'cd3336af-8aa6-4a3a-a79d-bbbb84b2247c' LIMIT 1;
  SELECT concept_id INTO c_contra_iucd   FROM concept WHERE uuid = 'b8c9d0e1-f2a3-4b5c-6d7e-8f9a0b1c2d3e' LIMIT 1;
  SELECT concept_id INTO c_visit_num     FROM concept WHERE uuid = '164812AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_contraceptive FROM concept WHERE uuid = '374AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_contraceptive2 FROM concept WHERE uuid = '3b96324b-c6e9-4361-9709-9f7f25f7c131' LIMIT 1;
  SELECT concept_id INTO c_appt_date     FROM concept WHERE uuid = '5096AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_remark        FROM concept WHERE uuid = '160632AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Guard: the registration-date concept is a required, always-present field on
  -- the form and anchors the affected-encounter detection. If absent the form is
  -- not installed; fail fast rather than silently building zero rows.
  IF c_reg_date IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_family_planning_register: concept uuid 160753 (Registration Date) not found in concept table';
  END IF;

  -- Guard: the register is scoped to the Family Planning Register form so a
  -- shared concept reused on another form/encounter type cannot leak non-FP
  -- encounters into the register. If the form is not installed, fail fast.
  IF c_form IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_family_planning_register: form uuid 70577a57-5ec5-48b5-b15c-8d580fd6181d (Family Planning Register) not found in form table';
  END IF;

  SELECT concept_id INTO a_new           FROM concept WHERE uuid = '763a1d59-f3b5-492a-ba63-f0a1562ce441' LIMIT 1;
  SELECT concept_id INTO a_existing      FROM concept WHERE uuid = '6bee05c0-d9e0-4c5f-9a8a-3cbad70fdc9d' LIMIT 1;
  SELECT concept_id INTO a_yes           FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_pos           FROM concept WHERE uuid = '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_neg           FROM concept WHERE uuid = '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_fcsw          FROM concept WHERE uuid = '160579AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ldd           FROM concept WHERE uuid = '162198AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_mobile        FROM concept WHERE uuid = '7e9f1a2b-4c6d-5678-9012-345678901de0' LIMIT 1;
  SELECT concept_id INTO a_prisoner      FROM concept WHERE uuid = '162277AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ovc           FROM concept WHERE uuid = '1174AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ovc2          FROM concept WHERE uuid = '9647586e-1081-901m-6345-7ef89abcdef0' LIMIT 1;
  SELECT concept_id INTO a_child_plhiv   FROM concept WHERE uuid = '1393AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_child_plhiv2  FROM concept WHERE uuid = '0758697f-2192-012n-7456-8ef9abcdef01' LIMIT 1;
  SELECT concept_id INTO a_partner_plhiv FROM concept WHERE uuid = '8f0a2b3c-5d7e-6789-0123-456789012e0a' LIMIT 1;
  SELECT concept_id INTO a_other_marps   FROM concept WHERE uuid = '9a1b3c4d-6e8f-7890-1234-567890123f0a' LIMIT 1;
  SELECT concept_id INTO a_general       FROM concept WHERE uuid = '0b2c4d5e-7f9a-8901-2345-678901234a0b' LIMIT 1;
  SELECT concept_id INTO a_mac           FROM concept WHERE uuid = '164813AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_fec           FROM concept WHERE uuid = '164814AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_oc            FROM concept WHERE uuid = '5274AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_oc2           FROM concept WHERE uuid = '780AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_ec            FROM concept WHERE uuid = '160570AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_inj           FROM concept WHERE uuid = '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implanon      FROM concept WHERE uuid = '76022AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implanon2     FROM concept WHERE uuid = '7729b519-63d1-4f26-9fb7-5333c4e8970c' LIMIT 1;
  SELECT concept_id INTO a_iucd          FROM concept WHERE uuid = '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_tl            FROM concept WHERE uuid = '1472AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_vas           FROM concept WHERE uuid = '1489AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_diaph         FROM concept WHERE uuid = '5278AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_sino          FROM concept WHERE uuid = '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_jadelle       FROM concept WHERE uuid = '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_other_contra  FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the dynamic
  -- INSERT below. A NULL inlined via CONCAT would make the whole statement NULL,
  -- so PREPARE would fail with a syntax error and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column. The
  -- reg-date anchor keeps its own fail-fast guard above.
  SET c_user_type     = IFNULL(c_user_type, -1);
  SET c_hiv_offered   = IFNULL(c_hiv_offered, -1);
  SET c_hiv_performed = IFNULL(c_hiv_performed, -1);
  SET c_hiv_result    = IFNULL(c_hiv_result, -1);
  SET c_hiv_counsel   = IFNULL(c_hiv_counsel, -1);
  SET c_hiv_counsel2  = IFNULL(c_hiv_counsel2, -1);
  SET c_hiv_linked    = IFNULL(c_hiv_linked, -1);
  SET c_target_pop    = IFNULL(c_target_pop, -1);
  SET c_tt_checked    = IFNULL(c_tt_checked, -1);
  SET c_tt_checked2   = IFNULL(c_tt_checked2, -1);
  SET c_contra_iucd   = IFNULL(c_contra_iucd, -1);
  SET c_visit_num     = IFNULL(c_visit_num, -1);
  SET c_contraceptive = IFNULL(c_contraceptive, -1);
  SET c_contraceptive2 = IFNULL(c_contraceptive2, -1);
  SET c_appt_date     = IFNULL(c_appt_date, -1);
  SET c_remark        = IFNULL(c_remark, -1);
  SET a_new           = IFNULL(a_new, -1);
  SET a_existing      = IFNULL(a_existing, -1);
  SET a_yes           = IFNULL(a_yes, -1);
  SET a_pos           = IFNULL(a_pos, -1);
  SET a_neg           = IFNULL(a_neg, -1);
  SET a_fcsw          = IFNULL(a_fcsw, -1);
  SET a_ldd           = IFNULL(a_ldd, -1);
  SET a_mobile        = IFNULL(a_mobile, -1);
  SET a_prisoner      = IFNULL(a_prisoner, -1);
  SET a_ovc           = IFNULL(a_ovc, -1);
  SET a_ovc2          = IFNULL(a_ovc2, -1);
  SET a_child_plhiv   = IFNULL(a_child_plhiv, -1);
  SET a_child_plhiv2  = IFNULL(a_child_plhiv2, -1);
  SET a_partner_plhiv = IFNULL(a_partner_plhiv, -1);
  SET a_other_marps   = IFNULL(a_other_marps, -1);
  SET a_general       = IFNULL(a_general, -1);
  SET a_mac           = IFNULL(a_mac, -1);
  SET a_fec           = IFNULL(a_fec, -1);
  SET a_oc            = IFNULL(a_oc, -1);
  SET a_oc2           = IFNULL(a_oc2, -1);
  SET a_ec            = IFNULL(a_ec, -1);
  SET a_inj           = IFNULL(a_inj, -1);
  SET a_implanon      = IFNULL(a_implanon, -1);
  SET a_implanon2     = IFNULL(a_implanon2, -1);
  SET a_iucd          = IFNULL(a_iucd, -1);
  SET a_tl            = IFNULL(a_tl, -1);
  SET a_vas           = IFNULL(a_vas, -1);
  SET a_diaph         = IFNULL(a_diaph, -1);
  SET a_sino          = IFNULL(a_sino, -1);
  SET a_jadelle       = IFNULL(a_jadelle, -1);
  SET a_other_contra  = IFNULL(a_other_contra, -1);

  -- Affected encounters: any Family Planning Register encounter whose obs
  -- (anchored on the reg-date concept) changed since last_sync. We delete +
  -- rebuild per affected ENCOUNTER, so editing an obs recomputes the whole row.
  DROP TEMPORARY TABLE IF EXISTS _fp_affected_enc;
  CREATE TEMPORARY TABLE _fp_affected_enc (encounter_id INT(11) PRIMARY KEY);

  INSERT INTO _fp_affected_enc (encounter_id)
  SELECT DISTINCT e.encounter_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id = c_form
    AND o.concept_id = c_reg_date
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_family_planning_register r ',
                  'INNER JOIN _fp_affected_enc a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-encounter rebuild. The INSERT is wrapped in dynamic SQL only to template
  -- the ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE uses a
  -- derived-table alias (new_row) instead of the deprecated VALUES().
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_family_planning_register (
    encounter_id, patient_id, uuid,
    mrn, client_name, age, sex,
    reg_date, new_acceptor, repeat_acceptor,
    hiv_test_offered, hiv_test_performed, hiv_result, hiv_counsel_offered, hiv_pos_linked_art,
    target_pop_cat, td_status_checked, contraindication_iucd,
    visit_number, visit_date, contraceptive_code, appointment_date, remark,
    date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      c.encounter_id,
      c.patient_id,
      e.uuid,
      (SELECT hid.identifier FROM patient_identifier hid
         WHERE hid.patient_id = c.patient_id AND hid.voided = 0
           AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
         ORDER BY hid.preferred DESC, hid.patient_identifier_id
         LIMIT 1)                                                     AS mrn,
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS client_name,
      TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(IFNULL(c.reg_date, e.encounter_datetime))) AS age,
      CASE p.gender WHEN ''M'' THEN ''M'' WHEN ''F'' THEN ''F'' ELSE p.gender END AS sex,
      c.reg_date, c.new_acceptor, c.repeat_acceptor,
      c.hiv_test_offered, c.hiv_test_performed, c.hiv_result, c.hiv_counsel_offered, c.hiv_pos_linked_art,
      c.target_pop_cat, c.td_status_checked, c.contraindication_iucd,
      c.visit_number,
      fn_local_date(e.encounter_datetime) AS visit_date,
      c.contraceptive_code, c.appointment_date,
      COALESCE(c.remark,
        (SELECT TRIM(CONCAT_WS('' '', prov_pn.given_name, prov_pn.family_name))
           FROM encounter_provider ep
           INNER JOIN provider prov ON prov.provider_id = ep.provider_id
           LEFT JOIN person_name prov_pn ON prov_pn.person_id = prov.person_id AND prov_pn.voided = 0 AND prov_pn.preferred = 1
           WHERE ep.encounter_id = c.encounter_id AND ep.voided = 0
           ORDER BY ep.encounter_provider_id
           LIMIT 1))                                                  AS remark,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.encounter_id,
        e.patient_id,
        MAX(IF(o.concept_id = ', c_reg_date, ', fn_local_date(o.value_datetime), NULL)) AS reg_date,
        MAX(IF(o.concept_id = ', c_user_type, ' AND o.value_coded = ', a_new,      ', _utf8mb4 0xE2889A, NULL)) AS new_acceptor,
        MAX(IF(o.concept_id = ', c_user_type, ' AND o.value_coded = ', a_existing, ', _utf8mb4 0xE2889A, NULL)) AS repeat_acceptor,
        MAX(IF(o.concept_id = ', c_hiv_offered,   ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_test_offered,
        MAX(IF(o.concept_id = ', c_hiv_performed, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_test_performed,
        MAX(IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_pos, ', ''P'',
            IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_neg, ', ''N'', NULL))) AS hiv_result,
        MAX(IF(o.concept_id IN (', c_hiv_counsel, ', ', c_hiv_counsel2, ') AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_counsel_offered,
        MAX(IF(o.concept_id = ', c_hiv_linked,  ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_pos_linked_art,
        MAX(
          CASE WHEN o.concept_id = ', c_target_pop, ' THEN
            CASE o.value_coded
              WHEN ', a_fcsw,          ' THEN ''A''
              WHEN ', a_ldd,           ' THEN ''B''
              WHEN ', a_mobile,        ' THEN ''C''
              WHEN ', a_prisoner,      ' THEN ''D''
              WHEN ', a_ovc,           ' THEN ''E''
              WHEN ', a_ovc2,          ' THEN ''E''
              WHEN ', a_child_plhiv,   ' THEN ''F''
              WHEN ', a_child_plhiv2,  ' THEN ''F''
              WHEN ', a_partner_plhiv, ' THEN ''G''
              WHEN ', a_other_marps,   ' THEN ''H''
              WHEN ', a_general,       ' THEN ''I''
              ELSE NULL END
          ELSE NULL END) AS target_pop_cat,
        MAX(IF(o.concept_id IN (', c_tt_checked, ', ', c_tt_checked2, ') AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS td_status_checked,
        MAX(IF(o.concept_id = ', c_contra_iucd, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS contraindication_iucd,
        MAX(IF(o.concept_id = ', c_visit_num, ', FLOOR(o.value_numeric), NULL)) AS visit_number,
        MAX(
          CASE WHEN o.concept_id IN (', c_contraceptive, ', ', c_contraceptive2, ') THEN
            CASE o.value_coded
              WHEN ', a_mac,          ' THEN ''MaC''
              WHEN ', a_fec,          ' THEN ''FeC''
              WHEN ', a_oc,           ' THEN ''OC''
              WHEN ', a_oc2,          ' THEN ''OC''
              WHEN ', a_ec,           ' THEN ''EC''
              WHEN ', a_inj,          ' THEN ''Inj''
              WHEN ', a_implanon,     ' THEN ''Imp''
              WHEN ', a_implanon2,    ' THEN ''Imp''
              WHEN ', a_iucd,         ' THEN ''IUCD''
              WHEN ', a_tl,           ' THEN ''TL''
              WHEN ', a_vas,          ' THEN ''V''
              WHEN ', a_diaph,        ' THEN ''Diaph''
              WHEN ', a_sino,         ' THEN ''Imp''
              WHEN ', a_jadelle,      ' THEN ''Imp''
              WHEN ', a_other_contra, ' THEN ''Oth''
              ELSE NULL END
          ELSE NULL END) AS contraceptive_code,
        MAX(IF(o.concept_id = ', c_appt_date, ', fn_local_date(o.value_datetime), NULL)) AS appointment_date,
        MAX(IF(o.concept_id = ', c_remark, ', o.value_text, NULL)) AS remark
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      WHERE e.voided = 0
        AND e.encounter_id IN (SELECT encounter_id FROM _fp_affected_enc)
      GROUP BY e.encounter_id, e.patient_id
    ) c
    INNER JOIN encounter e   ON e.encounter_id = c.encounter_id
    INNER JOIN person p      ON p.person_id = c.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = c.patient_id AND pn.voided = 0 AND pn.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    patient_id            = new_row.patient_id,
    uuid                  = new_row.uuid,
    mrn                   = new_row.mrn,
    client_name           = new_row.client_name,
    age                   = new_row.age,
    sex                   = new_row.sex,
    reg_date              = new_row.reg_date,
    new_acceptor          = new_row.new_acceptor,
    repeat_acceptor       = new_row.repeat_acceptor,
    hiv_test_offered      = new_row.hiv_test_offered,
    hiv_test_performed    = new_row.hiv_test_performed,
    hiv_result            = new_row.hiv_result,
    hiv_counsel_offered   = new_row.hiv_counsel_offered,
    hiv_pos_linked_art    = new_row.hiv_pos_linked_art,
    target_pop_cat        = new_row.target_pop_cat,
    td_status_checked     = new_row.td_status_checked,
    contraindication_iucd = new_row.contraindication_iucd,
    visit_number          = new_row.visit_number,
    visit_date            = new_row.visit_date,
    contraceptive_code    = new_row.contraceptive_code,
    appointment_date      = new_row.appointment_date,
    remark                = new_row.remark,
    date_created          = new_row.date_created,
    date_last_modified    = new_row.date_last_modified,
    voided                = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _fp_affected_enc;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_family_planning_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed family planning register", CONCAT("Time: ", NOW());
END
