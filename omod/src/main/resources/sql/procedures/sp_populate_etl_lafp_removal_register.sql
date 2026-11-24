CREATE PROCEDURE sp_populate_etl_lafp_removal_register(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Long Acting Family Planning Removal Register" (uuid
  -- fa6b8584-5128-4871-8146-c819fd7188b2). One removal visit = one encounter =
  -- one register row, so this is a per-encounter pivot (no per-patient
  -- denormalization), mirroring the family planning register.
  --
  -- Concepts are resolved from uuid -> concept_id at runtime to avoid hardcoding
  -- numeric ids that may differ per tenant dictionary.
  --
  -- Affected-encounter detection is scoped to encounter.form_id of the LAFP
  -- Removal Register form so a shared concept reused on another form cannot leak
  -- non-LAFP encounters into the register. mrn and the provider signature are
  -- pulled via single-row correlated subqueries (ORDER BY ... LIMIT 1) so
  -- multiple identifiers or encounter providers cannot multiply the row.
  --
  -- Several paper columns map to a SINGLE coded obs whose answer drives a row of
  -- tick columns or a code:
  --   * Yes/No obs    -> tick when answer = Yes (cols 12,13,15,16,18)
  --   * HIV Result    -> P / N (col 14)
  --   * LAFP type     -> Imp / IUCD / Oth (col 7)
  --   * LAFP place    -> WI / 1 / 2 / 3 / 4 (col 8)
  --   * Reason        -> a..e (col 11)
  --   * Target Pop.   -> single letter code A..I (col 17)
  --
  -- Where the form moved a question or answer to a new concept, both the old
  -- and the new concept are read (the *2 variables), so visits saved before
  -- and after the change land in the same column.
  --
  -- On the current form, 374 is the post-removal contraceptive method; on
  -- visits saved on the earlier form it was the type of LAFP used. lafp_type
  -- therefore reads 374 only on visits that carry none of the current form's
  -- concepts (c_new_*). Otherwise it reads the type used (3b96324b-…), else
  -- the type removed (a81d4664-…).
  --
  -- Paper col 10 (LAFP method duration used in months) is one numeric field on
  -- the current form; the earlier form had one numeric field per method type
  -- (Implanon / Sino-implant / Jadelle / IUD / Other LAFP). duration_months
  -- takes whichever of those obs is present for the encounter.
  --
  -- The current form has no registration-date field; reg_date falls back to
  -- the visit date.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form          INT;  -- LAFP Removal Register form fa6b8584-…
  -- form obs concepts (resolved from uuids)
  DECLARE c_reg_date      INT;  -- Registration date          160753
  DECLARE c_insertion     INT;  -- Date of insertion          16e4f22a-…
  DECLARE c_lafp_type     INT;  -- Type of LAFP used          374 (older visits)
  DECLARE c_lafp_type2    INT;  -- Type of LAFP used          3b96324b-… (current form)
  DECLARE c_type_removed  INT;  -- Type of LAFP removed       a81d4664-…
  DECLARE c_lafp_place    INT;  -- Place of LAFP received     0d5e6f70-…
  DECLARE c_removal_date  INT;  -- Date of Removal service    5474bf3c-…
  DECLARE c_reason        INT;  -- Reason for removal         a192b3c4-…
  DECLARE c_hiv_offered   INT;  -- HIV test offered           164163
  DECLARE c_hiv_performed INT;  -- HIV test performed         164401
  DECLARE c_hiv_result    INT;  -- HIV Test Result            1169 (older visits)
  DECLARE c_hiv_result2   INT;  -- HIV Test Result            a90ebc9e-… (current form)
  DECLARE c_hiv_counsel   INT;  -- HIV Specific counseling    af6b6a00-…
  DECLARE c_hiv_linked    INT;  -- HIV positive linked ART    e2dfa849-…
  DECLARE c_target_pop    INT;  -- Target Population Category 4f8a2b1c-…
  DECLARE c_post_contra   INT;  -- Post removal Contraceptive 809ed07d-…
  DECLARE c_mrn           INT;  -- Medical Record Number obs  161655
  DECLARE c_client_name   INT;  -- Name of client             1473
  DECLARE c_age           INT;  -- Age                        1532
  DECLARE c_remark        INT;  -- Remark                     165095 (older visits)
  DECLARE c_remark2       INT;  -- Remark                     c0a51001-… (current form)
  -- duration-used-in-months obs (one numeric field per method, paper col 10)
  DECLARE c_dur_implanon  INT;  -- Implanon duration          6314253d-…
  DECLARE c_dur_sino      INT;  -- Sino-implant duration      7425364e-…
  DECLARE c_dur_jadelle   INT;  -- Jadelle duration           d2d5eaca-…
  DECLARE c_dur_iud       INT;  -- IUD duration               5def6330-…
  DECLARE c_dur_other     INT;  -- Other LAFP duration        8536475f-…
  DECLARE c_duration      INT;  -- LAFP duration (months)     baee2853-… (current form)
  -- generic answer concepts
  DECLARE a_yes           INT;  -- Yes                        1065
  DECLARE a_pos           INT;  -- Positive                   703
  DECLARE a_neg           INT;  -- Negative                   664
  -- LAFP type answer concepts
  DECLARE a_implant       INT;  -- Implant / Sino-Implant     1359
  DECLARE a_iucd          INT;  -- IUCD                       5279 (older visits)
  DECLARE a_iucd2         INT;  -- IUCD                       5275 (current form)
  DECLARE a_implanon      INT;  -- Implanon                   7729b519-…
  DECLARE a_jadelle       INT;  -- Jadelle                    1873
  DECLARE a_surgical      INT;  -- Surgical Method            5276
  DECLARE a_other_type    INT;  -- Other Type                 5622
  -- LAFP place answer concepts
  DECLARE a_within        INT;  -- Within facility (WI)       1e6f7081-…
  DECLARE a_hospital      INT;  -- Hospital - Out of Facility 1537 (older visits)
  DECLARE a_hospital2     INT;  -- Hospital - Out of Facility 2f708192-… (current form)
  DECLARE a_hcenter       INT;  -- Health Center - Out        1536 (older visits)
  DECLARE a_hcenter2      INT;  -- Health Center - Out        3081920a-… (current form)
  DECLARE a_hpost         INT;  -- Health Post  - Out         4192031b-…
  DECLARE a_private       INT;  -- Private Clinic - Out       1538 (older visits)
  DECLARE a_private2      INT;  -- Private Clinic - Out       5203142c-… (current form)
  -- removal reason answer concepts
  DECLARE a_recommended   INT;  -- On recommended time        9647586a-…
  DECLARE a_side_effect   INT;  -- LAFP Side Effect           1778 (older visits)
  DECLARE a_side_effect2  INT;  -- LAFP Side Effect           0758697b-… (current form)
  DECLARE a_want_preg     INT;  -- Want to get Pregnant       160571
  DECLARE a_misconception INT;  -- Misconception              1869708c-…
  DECLARE a_other_reason  INT;  -- Other                      5622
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

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing LAFP removal register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = 'fa6b8584-5128-4871-8146-c819fd7188b2' LIMIT 1;

  SELECT concept_id INTO c_reg_date      FROM concept WHERE uuid = '160753AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_insertion     FROM concept WHERE uuid = '16e4f22a-3e7c-4ca0-a566-2d5cc064a33c' LIMIT 1;
  SELECT concept_id INTO c_lafp_type     FROM concept WHERE uuid = '374AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_lafp_type2    FROM concept WHERE uuid = '3b96324b-c6e9-4361-9709-9f7f25f7c131' LIMIT 1;
  SELECT concept_id INTO c_type_removed  FROM concept WHERE uuid = 'a81d4664-5308-5a02-a4e6-bf06e6b5e2dc' LIMIT 1;
  SELECT concept_id INTO c_lafp_place    FROM concept WHERE uuid = '0d5e6f70-8192-0123-def4-456789012345' LIMIT 1;
  SELECT concept_id INTO c_removal_date  FROM concept WHERE uuid = '5474bf3c-ab47-441f-848a-9640cb5c6056' LIMIT 1;
  SELECT concept_id INTO c_reason        FROM concept WHERE uuid = 'a192b3c4-d5e6-f789-0123-456789abcdef' LIMIT 1;
  SELECT concept_id INTO c_hiv_offered   FROM concept WHERE uuid = '164163AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_performed FROM concept WHERE uuid = '164401AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_result    FROM concept WHERE uuid = '1169AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_result2   FROM concept WHERE uuid = 'a90ebc9e-53b4-4a31-bf19-c5e474efe62d' LIMIT 1;
  SELECT concept_id INTO c_hiv_counsel   FROM concept WHERE uuid = 'af6b6a00-bcd9-4f86-9f7f-4735f3069669' LIMIT 1;
  SELECT concept_id INTO c_hiv_linked    FROM concept WHERE uuid = 'e2dfa849-7927-485b-8005-075e1000e601' LIMIT 1;
  SELECT concept_id INTO c_target_pop    FROM concept WHERE uuid = '4f8a2b1c-3d5e-4567-8901-234567890abc' LIMIT 1;
  SELECT concept_id INTO c_post_contra   FROM concept WHERE uuid = '809ed07d-803f-43b9-aa6a-1d11475fd08b' LIMIT 1;
  SELECT concept_id INTO c_mrn           FROM concept WHERE uuid = '161655AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_client_name   FROM concept WHERE uuid = '1473AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_age           FROM concept WHERE uuid = '1532AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_remark        FROM concept WHERE uuid = '165095AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_remark2       FROM concept WHERE uuid = 'c0a51001-0000-4000-8000-000000000002' LIMIT 1;
  SELECT concept_id INTO c_dur_implanon  FROM concept WHERE uuid = '6314253d-e758-6789-3012-456fabcdef01' LIMIT 1;
  SELECT concept_id INTO c_dur_sino      FROM concept WHERE uuid = '7425364e-f869-789a-4123-567abcdef012' LIMIT 1;
  SELECT concept_id INTO c_dur_jadelle   FROM concept WHERE uuid = 'd2d5eaca-8fa4-463f-94b4-7e0a487dfd3f' LIMIT 1;
  SELECT concept_id INTO c_dur_iud       FROM concept WHERE uuid = '5def6330-0816-4efb-a9e3-131aa6020392' LIMIT 1;
  SELECT concept_id INTO c_dur_other     FROM concept WHERE uuid = '8536475f-0970-890b-5234-678bcdef0123' LIMIT 1;
  SELECT concept_id INTO c_duration      FROM concept WHERE uuid = 'baee2853-f838-5b70-97fe-759fda487e97' LIMIT 1;

  -- Guard: the register is scoped to the LAFP Removal Register form so a shared
  -- concept reused on another form/encounter type cannot leak non-LAFP
  -- encounters into the register. If the form is not installed, fail fast.
  IF c_form IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'sp_populate_etl_lafp_removal_register: form uuid fa6b8584-5128-4871-8146-c819fd7188b2 (Long Acting Family Planning Removal Register) not found in form table';
  END IF;

  SELECT concept_id INTO a_yes           FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_pos           FROM concept WHERE uuid = '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_neg           FROM concept WHERE uuid = '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implant       FROM concept WHERE uuid = '1359AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_iucd          FROM concept WHERE uuid = '5279AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_iucd2         FROM concept WHERE uuid = '5275AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_implanon      FROM concept WHERE uuid = '7729b519-63d1-4f26-9fb7-5333c4e8970c' LIMIT 1;
  SELECT concept_id INTO a_jadelle       FROM concept WHERE uuid = '1873AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_surgical      FROM concept WHERE uuid = '5276AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_other_type    FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_within        FROM concept WHERE uuid = '1e6f7081-9203-1234-ef56-789012345abc' LIMIT 1;
  SELECT concept_id INTO a_hospital      FROM concept WHERE uuid = '1537AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_hospital2     FROM concept WHERE uuid = '2f708192-a314-2345-f678-90123456bcde' LIMIT 1;
  SELECT concept_id INTO a_hcenter       FROM concept WHERE uuid = '1536AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_hcenter2      FROM concept WHERE uuid = '3081920a-b425-3456-0789-123456cdefab' LIMIT 1;
  SELECT concept_id INTO a_hpost         FROM concept WHERE uuid = '4192031b-c536-4567-1890-23456defabcd' LIMIT 1;
  SELECT concept_id INTO a_private       FROM concept WHERE uuid = '1538AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_private2      FROM concept WHERE uuid = '5203142c-d647-5678-2901-3456efabcdef' LIMIT 1;
  SELECT concept_id INTO a_recommended   FROM concept WHERE uuid = '9647586a-1081-901c-6345-789cdef01234' LIMIT 1;
  SELECT concept_id INTO a_side_effect   FROM concept WHERE uuid = '1778AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_side_effect2  FROM concept WHERE uuid = '0758697b-2192-012d-7456-89def0123456' LIMIT 1;
  SELECT concept_id INTO a_want_preg     FROM concept WHERE uuid = '160571AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_misconception FROM concept WHERE uuid = '1869708c-3203-123e-8567-9ef012345678' LIMIT 1;
  SELECT concept_id INTO a_other_reason  FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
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

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the dynamic
  -- INSERT below. A NULL inlined via CONCAT would make the whole statement NULL,
  -- so PREPARE would fail with a syntax error and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column.
  SET c_reg_date      = IFNULL(c_reg_date, -1);
  SET c_insertion     = IFNULL(c_insertion, -1);
  SET c_lafp_type     = IFNULL(c_lafp_type, -1);
  SET c_lafp_place    = IFNULL(c_lafp_place, -1);
  SET c_removal_date  = IFNULL(c_removal_date, -1);
  SET c_reason        = IFNULL(c_reason, -1);
  SET c_hiv_offered   = IFNULL(c_hiv_offered, -1);
  SET c_hiv_performed = IFNULL(c_hiv_performed, -1);
  SET c_hiv_result    = IFNULL(c_hiv_result, -1);
  SET c_hiv_counsel   = IFNULL(c_hiv_counsel, -1);
  SET c_hiv_linked    = IFNULL(c_hiv_linked, -1);
  SET c_target_pop    = IFNULL(c_target_pop, -1);
  SET c_post_contra   = IFNULL(c_post_contra, -1);
  SET c_mrn           = IFNULL(c_mrn, -1);
  SET c_client_name   = IFNULL(c_client_name, -1);
  SET c_age           = IFNULL(c_age, -1);
  SET c_remark        = IFNULL(c_remark, -1);
  SET c_dur_implanon  = IFNULL(c_dur_implanon, -1);
  SET c_dur_sino      = IFNULL(c_dur_sino, -1);
  SET c_dur_jadelle   = IFNULL(c_dur_jadelle, -1);
  SET c_dur_iud       = IFNULL(c_dur_iud, -1);
  SET c_dur_other     = IFNULL(c_dur_other, -1);
  SET a_yes           = IFNULL(a_yes, -1);
  SET a_pos           = IFNULL(a_pos, -1);
  SET a_neg           = IFNULL(a_neg, -1);
  SET a_implant       = IFNULL(a_implant, -1);
  SET a_iucd          = IFNULL(a_iucd, -1);
  SET a_other_type    = IFNULL(a_other_type, -1);
  SET a_within        = IFNULL(a_within, -1);
  SET a_hospital      = IFNULL(a_hospital, -1);
  SET a_hcenter       = IFNULL(a_hcenter, -1);
  SET a_hpost         = IFNULL(a_hpost, -1);
  SET a_private       = IFNULL(a_private, -1);
  SET a_recommended   = IFNULL(a_recommended, -1);
  SET a_side_effect   = IFNULL(a_side_effect, -1);
  SET a_want_preg     = IFNULL(a_want_preg, -1);
  SET a_misconception = IFNULL(a_misconception, -1);
  SET a_other_reason  = IFNULL(a_other_reason, -1);
  SET a_fcsw          = IFNULL(a_fcsw, -1);
  SET a_ldd           = IFNULL(a_ldd, -1);
  SET a_mobile        = IFNULL(a_mobile, -1);
  SET a_prisoner      = IFNULL(a_prisoner, -1);
  SET a_ovc           = IFNULL(a_ovc, -1);
  SET a_child_plhiv   = IFNULL(a_child_plhiv, -1);
  SET a_partner_plhiv = IFNULL(a_partner_plhiv, -1);
  SET a_other_marps   = IFNULL(a_other_marps, -1);
  SET a_general       = IFNULL(a_general, -1);
  SET c_lafp_type2    = IFNULL(c_lafp_type2, -1);
  SET c_type_removed  = IFNULL(c_type_removed, -1);
  SET c_hiv_result2   = IFNULL(c_hiv_result2, -1);
  SET c_remark2       = IFNULL(c_remark2, -1);
  SET c_duration      = IFNULL(c_duration, -1);
  SET a_iucd2         = IFNULL(a_iucd2, -1);
  SET a_implanon      = IFNULL(a_implanon, -1);
  SET a_jadelle       = IFNULL(a_jadelle, -1);
  SET a_surgical      = IFNULL(a_surgical, -1);
  SET a_hospital2     = IFNULL(a_hospital2, -1);
  SET a_hcenter2      = IFNULL(a_hcenter2, -1);
  SET a_private2      = IFNULL(a_private2, -1);
  SET a_side_effect2  = IFNULL(a_side_effect2, -1);
  SET a_ovc2          = IFNULL(a_ovc2, -1);
  SET a_child_plhiv2  = IFNULL(a_child_plhiv2, -1);

  -- Affected encounters: any LAFP Removal Register encounter whose obs changed
  -- since last_sync. We delete + rebuild per affected ENCOUNTER, so editing an
  -- obs recomputes the whole row. Detection is by form_id (not a single anchor
  -- concept) because the removal-date field is optional on the form.
  DROP TEMPORARY TABLE IF EXISTS _lafp_affected_enc;
  CREATE TEMPORARY TABLE _lafp_affected_enc (encounter_id INT(11) PRIMARY KEY);

  INSERT INTO _lafp_affected_enc (encounter_id)
  SELECT DISTINCT e.encounter_id
  FROM encounter e
  LEFT JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE e.form_id = c_form
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_lafp_removal_register r ',
                  'INNER JOIN _lafp_affected_enc a ON a.encounter_id = r.encounter_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-encounter rebuild. The INSERT is wrapped in dynamic SQL only to template
  -- the ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE uses a
  -- derived-table alias (new_row) instead of the deprecated VALUES().
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_lafp_removal_register (
    encounter_id, patient_id, uuid,
    mrn, client_name, age,
    reg_date, insertion_date, lafp_type, lafp_place,
    removal_date, duration_months, removal_reason,
    hiv_test_offered, hiv_test_performed, hiv_result, hiv_counsel_offered, hiv_pos_linked_art,
    target_pop_cat, post_removal_contra, remark,
    date_created, date_last_modified, voided
  )
  SELECT * FROM (
    SELECT
      c.encounter_id,
      c.patient_id,
      e.uuid,
      COALESCE(c.mrn_obs,
        (SELECT hid.identifier FROM patient_identifier hid
           WHERE hid.patient_id = c.patient_id AND hid.voided = 0
             AND hid.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
           ORDER BY hid.preferred DESC, hid.patient_identifier_id
           LIMIT 1))                                                  AS mrn,
      COALESCE(c.client_name_obs,
        TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name))) AS client_name,
      COALESCE(c.age_obs,
        TIMESTAMPDIFF(YEAR, p.birthdate, fn_local_date(IFNULL(c.removal_date, e.encounter_datetime)))) AS age,
      c.reg_date, c.insertion_date, c.lafp_type, c.lafp_place,
      c.removal_date, c.duration_months, c.removal_reason,
      c.hiv_test_offered, c.hiv_test_performed, c.hiv_result, c.hiv_counsel_offered, c.hiv_pos_linked_art,
      c.target_pop_cat, c.post_removal_contra, c.remark,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.encounter_id,
        e.patient_id,
        MAX(IF(o.concept_id = ', c_mrn, ', o.value_text, NULL)) AS mrn_obs,
        MAX(IF(o.concept_id = ', c_client_name, ', o.value_text, NULL)) AS client_name_obs,
        MAX(IF(o.concept_id = ', c_age, ', FLOOR(o.value_numeric), NULL)) AS age_obs,
        COALESCE(MAX(IF(o.concept_id = ', c_reg_date, ', fn_local_date(o.value_datetime), NULL)),
                 fn_local_date(e.encounter_datetime)) AS reg_date,
        MAX(IF(o.concept_id = ', c_insertion, ', fn_local_date(o.value_datetime), NULL)) AS insertion_date,
        COALESCE(
          MAX(
            CASE WHEN o.concept_id = ', c_lafp_type2, ' THEN
              CASE o.value_coded
                WHEN ', a_implant,    ' THEN ''Imp''
                WHEN ', a_iucd2,      ' THEN ''IUCD''
                WHEN ', a_surgical,   ' THEN ''Oth''
                WHEN ', a_other_type, ' THEN ''Oth''
                ELSE NULL END
            ELSE NULL END),
          MAX(
            CASE WHEN o.concept_id = ', c_type_removed, ' THEN
              CASE o.value_coded
                WHEN ', a_implanon,   ' THEN ''Imp''
                WHEN ', a_jadelle,    ' THEN ''Imp''
                WHEN ', a_implant,    ' THEN ''Imp''
                WHEN ', a_iucd2,      ' THEN ''IUCD''
                WHEN ', a_other_type, ' THEN ''Oth''
                ELSE NULL END
            ELSE NULL END),
          IF(MAX(o.concept_id IN (', c_lafp_type2, ', ', c_type_removed, ', ', c_hiv_result2, ', ', c_remark2, ', ', c_duration, ')) = 0,
            MAX(
              CASE WHEN o.concept_id = ', c_lafp_type, ' THEN
                CASE o.value_coded
                  WHEN ', a_implant,    ' THEN ''Imp''
                  WHEN ', a_iucd,       ' THEN ''IUCD''
                  WHEN ', a_other_type, ' THEN ''Oth''
                  ELSE NULL END
              ELSE NULL END),
            NULL)) AS lafp_type,
        MAX(
          CASE WHEN o.concept_id = ', c_lafp_place, ' THEN
            CASE o.value_coded
              WHEN ', a_within,   ' THEN ''WI''
              WHEN ', a_hospital, ' THEN ''1''
              WHEN ', a_hospital2, ' THEN ''1''
              WHEN ', a_hcenter,  ' THEN ''2''
              WHEN ', a_hcenter2, ' THEN ''2''
              WHEN ', a_hpost,    ' THEN ''3''
              WHEN ', a_private,  ' THEN ''4''
              WHEN ', a_private2, ' THEN ''4''
              ELSE NULL END
          ELSE NULL END) AS lafp_place,
        MAX(IF(o.concept_id = ', c_removal_date, ', fn_local_date(o.value_datetime), NULL)) AS removal_date,
        MAX(IF(o.concept_id IN (', c_duration, ',', c_dur_implanon, ',', c_dur_sino, ',', c_dur_jadelle, ',', c_dur_iud, ',', c_dur_other, '),
               FLOOR(o.value_numeric), NULL)) AS duration_months,
        MAX(
          CASE WHEN o.concept_id = ', c_reason, ' THEN
            CASE o.value_coded
              WHEN ', a_recommended,   ' THEN ''a''
              WHEN ', a_side_effect,   ' THEN ''b''
              WHEN ', a_side_effect2,  ' THEN ''b''
              WHEN ', a_want_preg,     ' THEN ''c''
              WHEN ', a_misconception, ' THEN ''d''
              WHEN ', a_other_reason,  ' THEN ''e''
              ELSE NULL END
          ELSE NULL END) AS removal_reason,
        MAX(IF(o.concept_id = ', c_hiv_offered,   ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_test_offered,
        MAX(IF(o.concept_id = ', c_hiv_performed, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_test_performed,
        MAX(IF(o.concept_id IN (', c_hiv_result, ', ', c_hiv_result2, ') AND o.value_coded = ', a_pos, ', ''P'',
            IF(o.concept_id IN (', c_hiv_result, ', ', c_hiv_result2, ') AND o.value_coded = ', a_neg, ', ''N'', NULL))) AS hiv_result,
        MAX(IF(o.concept_id = ', c_hiv_counsel, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_counsel_offered,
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
        MAX(IF(o.concept_id = ', c_post_contra, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS post_removal_contra,
        MAX(IF(o.concept_id IN (', c_remark, ', ', c_remark2, '), o.value_text, NULL)) AS remark
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      WHERE e.voided = 0
        AND e.encounter_id IN (SELECT encounter_id FROM _lafp_affected_enc)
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
    reg_date              = new_row.reg_date,
    insertion_date        = new_row.insertion_date,
    lafp_type             = new_row.lafp_type,
    lafp_place            = new_row.lafp_place,
    removal_date          = new_row.removal_date,
    duration_months       = new_row.duration_months,
    removal_reason        = new_row.removal_reason,
    hiv_test_offered      = new_row.hiv_test_offered,
    hiv_test_performed    = new_row.hiv_test_performed,
    hiv_result            = new_row.hiv_result,
    hiv_counsel_offered   = new_row.hiv_counsel_offered,
    hiv_pos_linked_art    = new_row.hiv_pos_linked_art,
    target_pop_cat        = new_row.target_pop_cat,
    post_removal_contra   = new_row.post_removal_contra,
    remark                = new_row.remark,
    date_created          = new_row.date_created,
    date_last_modified    = new_row.date_last_modified,
    voided                = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _lafp_affected_enc;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_lafp_removal_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected);
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed LAFP removal register", CONCAT("Time: ", NOW());
END
