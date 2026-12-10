CREATE PROCEDURE sp_populate_etl_delivery_register(IN last_sync DATETIME)
proc: BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target table is referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  --
  -- Source form: "Delivery Summary" (uuid
  -- 1d1c5df2-de55-11eb-ba80-0242ac130004). One delivery visit = one encounter =
  -- one register row, so this is a per-encounter pivot (no per-patient
  -- denormalization, like the abortion care register).
  --
  -- Concepts are resolved from uuid -> concept_id at runtime to avoid hardcoding
  -- numeric ids that may differ per tenant dictionary.
  --
  -- Rebuilds the Delivery Summary encounters sp_etl_find_changed_encounters
  -- returns for last_sync (any change to the encounter, its obs, or the
  -- patient), so a shared concept reused on another form cannot leak
  -- non-delivery encounters into the register. Each is deleted, then
  -- re-inserted when it has a Date and Time of Birth obs and is not voided.
  -- mrn and managed_by are pulled via
  -- single-row correlated subqueries (ORDER BY ... LIMIT 1) so multiple
  -- identifiers or encounter providers cannot multiply the row.
  --
  -- Several paper columns map to a SINGLE coded obs whose answer drives a row of
  -- tick columns:
  --   * Mode of Delivery   -> SVD / Caesarean (emergency or elective) /
  --                           Forceps-Vacuum / Other procedures (assisted breech)
  --   * Uterotonic within one minute -> Uterotonic code (1=Oxytocin,
  --                           2=Misoprostol,3=Ergometrine); Other -> uterotonic_other
  --   * Placenta Delivered -> CCT tick
  --   * Outcome            -> Alive tick / Still-birth (Fresh/Macerated)
  --   * live_birth_count / still_birth_count -> number of babies (Baby A, B
  --                           and C obs groups) with outcome Alive / a fresh
  --                           or macerated still birth; both NULL when no
  --                           outcome is recorded
  --   * each complication  -> present tick; "Referred" if its answer = Referred
  --   * Sex                -> M / F
  --   * Essential NB Care  -> Vit K / TTC ticks, HBV contributes to vaccinated code
  --   * vaccinated_at_birth -> comma list of birth vaccines given (1=BCG date,
  --     2=bOPV/Polio-0 date, 3=HBV from Essential NB Care)
  --
  -- Paper columns 7,11,15,16,17,18,19,30,31,34,37,39,40,41,45,46,47,48,49,50,
  -- 51,52,53,54,55,56,57,58,59,60,61,62,63,64 have no clean source field on the
  -- current Delivery Summary form and are written as NULL (see sp_init_etl).
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  DECLARE c_form           INT;  -- Delivery Summary form 1d1c5df2-…
  -- form obs concepts (resolved from uuids)
  DECLARE c_delivery_dt    INT;  -- Date and Time of Birth    7a1b2c3d-…
  DECLARE c_delivery_type  INT;  -- Mode of Delivery          2392bb08-…
  DECLARE c_amtsl          INT;  -- Uterotonic within 1 min   d1a2b3c4-…
  DECLARE c_placenta       INT;  -- Placenta Delivered By     dba9b7fa-…
  DECLARE c_outcome        INT;  -- Outcome                   8e50019b-…
  DECLARE c_apgar1         INT;  -- APGAR 1 min               159603
  DECLARE c_apgar5         INT;  -- APGAR 5 min               159604
  DECLARE c_sex            INT;  -- Sex                       3071a2b3-…
  DECLARE c_weight         INT;  -- Birth Weight (g)          30415263-…
  DECLARE c_enc            INT;  -- Essential Newborn Care    4182b3c4-…-cd08
  DECLARE c_bcg_date       INT;  -- BCG Date                  4182b3c4-…-cde7
  DECLARE c_polio0_date    INT;  -- Polio 0 Date              b7e8f901-…
  DECLARE c_eclampsia      INT;  -- Eclampsia                 3f437d5c-…
  DECLARE c_aph            INT;  -- APH                       1ca5692c-…
  DECLARE c_pph            INT;  -- PPH                       0d2bd8e5-…
  DECLARE c_prom_sepsis    INT;  -- PROM/Sepsis               6215b2ce-…
  DECLARE c_obstructed     INT;  -- Obstructed/Prolonged      09d32fa6-…
  DECLARE c_ruptured       INT;  -- Ruptured Uterus           0b85ecdc-…
  DECLARE c_hiv_accepted   INT;  -- HIV Testing Accepted      164401
  DECLARE c_hiv_result     INT;  -- HIV Test Result           1396
  DECLARE c_feeding        INT;  -- Feeding Options           7835bc90-…
  DECLARE c_arv_mother     INT;  -- ARV Treatment Mother      8dc8b18b-…
  DECLARE c_arv_newborn    INT;  -- ARV Treatment Newborn     576026de-…
  DECLARE c_remark         INT;  -- Remark                    161011
  DECLARE c_delivered_by   INT;  -- Delivered by              c5f9623a-…
  -- specific answer concepts for the coded tick columns
  DECLARE a_svd            INT;  -- Spontaneous vaginal delivery 1170
  DECLARE a_caesarean      INT;  -- Caesarean section, emergency 159739
  DECLARE a_caesarean_el   INT;  -- Caesarean section, elective  9940841c-…
  DECLARE a_vacuum         INT;  -- Vacuum assisted delivery     b7b07c42-…
  DECLARE a_forceps        INT;  -- Forceps assisted delivery    dd55a56d-…
  DECLARE a_breech         INT;  -- Assisted breech vaginal delivery 1172
  DECLARE a_uter_other     INT;  -- Other (uterotonic)           5622
  DECLARE a_oxytocin       INT;  -- Oxytocin                  fb2c3d4e-…
  DECLARE a_misoprostol    INT;  -- Misoprostol               0c3d4e5f-…
  DECLARE a_ergometrine    INT;  -- Ergometrine               ea1b2c3d-…
  DECLARE a_cct            INT;  -- Controlled Cord Traction  40718293-…
  DECLARE a_alive          INT;  -- Alive Birth               e8b2caff-…
  DECLARE a_fresh_still    INT;  -- Fresh Still Birth         69397700-…
  DECLARE a_macer_still    INT;  -- Macerated Still Birth     b58ec93b-…
  DECLARE a_male           INT;  -- Male                      1534
  DECLARE a_female         INT;  -- Female                    1535
  DECLARE a_vitk           INT;  -- Vit K                     4293c4d5-…
  DECLARE a_ttc            INT;  -- TTC                       5293c4d5-…
  DECLARE a_hbv            INT;  -- HBV birth dose            7393c4d5-…
  DECLARE a_referred       INT;  -- Referred                  f672a8e7-…
  DECLARE a_pos            INT;  -- Positive                  703
  DECLARE a_neg            INT;  -- Negative                  664
  DECLARE a_yes            INT;  -- Yes                       1065

  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing delivery register", CONCAT("Time: ", NOW());

  SELECT form_id INTO c_form FROM form WHERE uuid = '1d1c5df2-de55-11eb-ba80-0242ac130004' LIMIT 1;

  SELECT concept_id INTO c_delivery_dt   FROM concept WHERE uuid = '7a1b2c3d-4e5f-6789-0123-456789abcde0' LIMIT 1;
  SELECT concept_id INTO c_delivery_type FROM concept WHERE uuid = '2392bb08-2801-4f3e-a59b-f9589d2e7422' LIMIT 1;
  SELECT concept_id INTO c_amtsl         FROM concept WHERE uuid = 'd1a2b3c4-5e6f-4789-8101-23456789abcd' LIMIT 1;
  SELECT concept_id INTO c_placenta      FROM concept WHERE uuid = 'dba9b7fa-e93c-45bb-b8b1-e02be4fe511d' LIMIT 1;
  SELECT concept_id INTO c_outcome       FROM concept WHERE uuid = '8e50019b-d524-4de5-bfb4-a5e5d77dd87c' LIMIT 1;
  SELECT concept_id INTO c_apgar1        FROM concept WHERE uuid = '159603AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_apgar5        FROM concept WHERE uuid = '159604AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_sex           FROM concept WHERE uuid = '3071a2b3-0415-2345-6789-012345abcd07' LIMIT 1;
  SELECT concept_id INTO c_weight        FROM concept WHERE uuid = '30415263-4758-6789-0123-456789345678' LIMIT 1;
  SELECT concept_id INTO c_enc           FROM concept WHERE uuid = '4182b3c4-1526-3456-7890-123456abcd08' LIMIT 1;
  SELECT concept_id INTO c_bcg_date      FROM concept WHERE uuid = '4182b3c4-1526-3456-7890-123456abcde7' LIMIT 1;
  SELECT concept_id INTO c_polio0_date   FROM concept WHERE uuid = 'b7e8f901-2134-463e-5a0f-234567890cde' LIMIT 1;
  SELECT concept_id INTO c_eclampsia     FROM concept WHERE uuid = '3f437d5c-897d-4d2d-a444-02fc4bf4f50b' LIMIT 1;
  SELECT concept_id INTO c_aph           FROM concept WHERE uuid = '1ca5692c-7375-4ed4-bf17-9456f3f03def' LIMIT 1;
  SELECT concept_id INTO c_pph           FROM concept WHERE uuid = '0d2bd8e5-37bf-4889-945f-29df444c1904' LIMIT 1;
  SELECT concept_id INTO c_prom_sepsis   FROM concept WHERE uuid = '6215b2ce-dbf4-4575-b450-17af0ce38df4' LIMIT 1;
  SELECT concept_id INTO c_obstructed    FROM concept WHERE uuid = '09d32fa6-38d5-4897-8bcc-b774217d6922' LIMIT 1;
  SELECT concept_id INTO c_ruptured      FROM concept WHERE uuid = '0b85ecdc-bb01-4620-8e38-2ec845269cdf' LIMIT 1;
  SELECT concept_id INTO c_hiv_accepted  FROM concept WHERE uuid = '164401AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_hiv_result    FROM concept WHERE uuid = '1396AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_feeding       FROM concept WHERE uuid = '7835bc90-5824-4771-8ef8-58837e1cff18' LIMIT 1;
  SELECT concept_id INTO c_arv_mother    FROM concept WHERE uuid = '8dc8b18b-d283-4821-a459-23f433a821d8' LIMIT 1;
  SELECT concept_id INTO c_arv_newborn   FROM concept WHERE uuid = '576026de-c255-4932-ac4c-688e09301115' LIMIT 1;
  SELECT concept_id INTO c_remark        FROM concept WHERE uuid = '161011AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO c_delivered_by  FROM concept WHERE uuid = 'c5f9623a-59c3-4d23-a236-47cb6b0563e2' LIMIT 1;

  -- Guard: the register is scoped to the Delivery Summary form so a shared
  -- concept reused on another form/encounter type cannot leak non-delivery
  -- encounters into the register. If the form is not installed, the run is skipped and logged.
  IF c_form IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_delivery_register', 'skipped', 'form uuid 1d1c5df2-de55-11eb-ba80-0242ac130004 (Delivery Summary) not found in form table');
    LEAVE proc;
  END IF;

  -- Guard: the delivery-datetime concept is a core, always-present field on the
  -- form and anchors the affected-encounter detection. If it is missing
  -- although the form is installed, the run is logged as failed.
  IF c_delivery_dt IS NULL THEN
    CALL sp_etl_log_not_loaded('etl_delivery_register', 'failed', 'concept uuid 7a1b2c3d-4e5f-6789-0123-456789abcde0 (Date and Time of Birth) not found in concept table');
    LEAVE proc;
  END IF;

  SELECT concept_id INTO a_svd         FROM concept WHERE uuid = '1170AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_caesarean   FROM concept WHERE uuid = '159739AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_caesarean_el FROM concept WHERE uuid = '9940841c-3758-4679-9123-456890abcd39' LIMIT 1;
  SELECT concept_id INTO a_vacuum      FROM concept WHERE uuid = 'b7b07c42-7251-4dc3-b10b-82e9fb17e5bd' LIMIT 1;
  SELECT concept_id INTO a_forceps     FROM concept WHERE uuid = 'dd55a56d-315f-47d4-aba4-e430533cccb8' LIMIT 1;
  SELECT concept_id INTO a_breech      FROM concept WHERE uuid = '1172AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_uter_other  FROM concept WHERE uuid = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_oxytocin    FROM concept WHERE uuid = 'fb2c3d4e-5061-4b72-9834-6789abcdef02' LIMIT 1;
  SELECT concept_id INTO a_misoprostol FROM concept WHERE uuid = '0c3d4e5f-6172-4c83-a945-789abcdef013' LIMIT 1;
  SELECT concept_id INTO a_ergometrine FROM concept WHERE uuid = 'ea1b2c3d-4f50-4a61-8723-56789abcde01' LIMIT 1;
  SELECT concept_id INTO a_cct         FROM concept WHERE uuid = '40718293-a5b6-40c7-e389-bcdef0123457' LIMIT 1;
  SELECT concept_id INTO a_alive       FROM concept WHERE uuid = 'e8b2caff-1807-443b-99bd-8915b6cb6c53' LIMIT 1;
  SELECT concept_id INTO a_fresh_still FROM concept WHERE uuid = '69397700-ca8a-4549-8d10-7a63a4db8eac' LIMIT 1;
  SELECT concept_id INTO a_macer_still FROM concept WHERE uuid = 'b58ec93b-99db-44bd-b5d8-8652b39bb20e' LIMIT 1;
  SELECT concept_id INTO a_male        FROM concept WHERE uuid = '1534AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_female      FROM concept WHERE uuid = '1535AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_vitk        FROM concept WHERE uuid = '4293c4d5-2637-4567-8901-234567abcd08' LIMIT 1;
  SELECT concept_id INTO a_ttc         FROM concept WHERE uuid = '5293c4d5-2637-4567-8901-234567abcd09' LIMIT 1;
  SELECT concept_id INTO a_hbv         FROM concept WHERE uuid = '7393c4d5-2637-4567-8901-234567abcd11' LIMIT 1;
  SELECT concept_id INTO a_referred    FROM concept WHERE uuid = 'f672a8e7-9fe6-42ce-a779-63da9c57a858' LIMIT 1;
  SELECT concept_id INTO a_pos         FROM concept WHERE uuid = '703AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_neg         FROM concept WHERE uuid = '664AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO a_yes         FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;

  -- Default any concept this tenant's dictionary does not contain to -1 (an id
  -- that never matches an obs) BEFORE the variables are inlined into the dynamic
  -- INSERT below. A NULL inlined via CONCAT would make the whole statement NULL,
  -- so PREPARE would fail with a syntax error and the rebuild would silently
  -- process zero rows. -1 instead just yields an always-blank column. The
  -- delivery-datetime anchor keeps its own fail-fast guard above.
  SET c_delivery_type = IFNULL(c_delivery_type, -1);
  SET c_amtsl         = IFNULL(c_amtsl, -1);
  SET c_placenta      = IFNULL(c_placenta, -1);
  SET c_outcome       = IFNULL(c_outcome, -1);
  SET c_apgar1        = IFNULL(c_apgar1, -1);
  SET c_apgar5        = IFNULL(c_apgar5, -1);
  SET c_sex           = IFNULL(c_sex, -1);
  SET c_weight        = IFNULL(c_weight, -1);
  SET c_enc           = IFNULL(c_enc, -1);
  SET c_bcg_date      = IFNULL(c_bcg_date, -1);
  SET c_polio0_date   = IFNULL(c_polio0_date, -1);
  SET c_eclampsia     = IFNULL(c_eclampsia, -1);
  SET c_aph           = IFNULL(c_aph, -1);
  SET c_pph           = IFNULL(c_pph, -1);
  SET c_prom_sepsis   = IFNULL(c_prom_sepsis, -1);
  SET c_obstructed    = IFNULL(c_obstructed, -1);
  SET c_ruptured      = IFNULL(c_ruptured, -1);
  SET c_hiv_accepted  = IFNULL(c_hiv_accepted, -1);
  SET c_hiv_result    = IFNULL(c_hiv_result, -1);
  SET c_feeding       = IFNULL(c_feeding, -1);
  SET c_arv_mother    = IFNULL(c_arv_mother, -1);
  SET c_arv_newborn   = IFNULL(c_arv_newborn, -1);
  SET c_remark        = IFNULL(c_remark, -1);
  SET c_delivered_by  = IFNULL(c_delivered_by, -1);
  SET a_svd           = IFNULL(a_svd, -1);
  SET a_caesarean     = IFNULL(a_caesarean, -1);
  SET a_caesarean_el  = IFNULL(a_caesarean_el, -1);
  SET a_breech        = IFNULL(a_breech, -1);
  SET a_uter_other    = IFNULL(a_uter_other, -1);
  SET a_vacuum        = IFNULL(a_vacuum, -1);
  SET a_forceps       = IFNULL(a_forceps, -1);
  SET a_oxytocin      = IFNULL(a_oxytocin, -1);
  SET a_misoprostol   = IFNULL(a_misoprostol, -1);
  SET a_ergometrine   = IFNULL(a_ergometrine, -1);
  SET a_cct           = IFNULL(a_cct, -1);
  SET a_alive         = IFNULL(a_alive, -1);
  SET a_fresh_still   = IFNULL(a_fresh_still, -1);
  SET a_macer_still   = IFNULL(a_macer_still, -1);
  SET a_male          = IFNULL(a_male, -1);
  SET a_female        = IFNULL(a_female, -1);
  SET a_vitk          = IFNULL(a_vitk, -1);
  SET a_ttc           = IFNULL(a_ttc, -1);
  SET a_hbv           = IFNULL(a_hbv, -1);
  SET a_referred      = IFNULL(a_referred, -1);
  SET a_pos           = IFNULL(a_pos, -1);
  SET a_neg           = IFNULL(a_neg, -1);
  SET a_yes           = IFNULL(a_yes, -1);

  -- Delivery Summary encounters to rebuild.
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;
  CREATE TEMPORARY TABLE _etl_forms (form_id INT(11) PRIMARY KEY);
  INSERT INTO _etl_forms (form_id) VALUES (c_form);
  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  CREATE TEMPORARY TABLE _etl_changed_enc (encounter_id INT(11) PRIMARY KEY);
  CALL sp_etl_find_changed_encounters(last_sync);

  -- A full load (last_sync NULL) starts from an empty table.
  IF last_sync IS NULL THEN
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_delivery_register');
  ELSE
    SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_delivery_register r ',
                    'INNER JOIN _etl_changed_enc a ON a.encounter_id = r.encounter_id');
  END IF;
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Per-encounter rebuild. The INSERT is wrapped in dynamic SQL only to template
  -- the ETL target schema; concept ids are inlined via CONCAT. Literal single
  -- quotes inside are doubled ('') for CONCAT. ON DUPLICATE KEY UPDATE uses a
  -- derived-table alias (new_row) instead of the deprecated VALUES().
  --
  -- delivery_datetime is stored in Ethiopian (UTC+03:00) wall-clock time, not as
  -- the raw UTC obs value, so a date-only delivery on the 21st stays on the 21st
  -- for any report that takes DATE() of it (same offset as fn_local_date). age
  -- therefore takes a plain DATE() of it rather than fn_local_date.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_delivery_register (
    encounter_id, patient_id, uuid,
    mrn, mother_name, age, kebele,
    delivery_datetime, svd, caesarean, forceps_vacuum, other_mode,
    uterotonic_code, uterotonic_other, cct,
    eclampsia, aph, pph, other_obstetric, referred,
    alive, apgar_1_5, sex, weight_grams, still_birth,
    live_birth_count, still_birth_count,
    vitamin_k, ttc_eye, vaccinated_at_birth,
    hiv_accepted, hiv_result, feeding_counseled, mother_art_regimen, newborn_arv,
    managed_by, remark,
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
      TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name)) AS mother_name,
      TIMESTAMPDIFF(YEAR, p.birthdate, IFNULL(DATE(c.delivery_datetime), fn_local_date(e.encounter_datetime))) AS age,
      pa.address5                                                          AS kebele,
      c.delivery_datetime,
      c.svd, c.caesarean, c.forceps_vacuum, c.other_mode,
      c.uterotonic_code, c.uterotonic_other, c.cct,
      c.eclampsia, c.aph, c.pph, c.other_obstetric, c.referred,
      c.alive, c.apgar_1_5, c.sex, c.weight_grams, c.still_birth,
      c.live_birth_count, c.still_birth_count,
      c.vitamin_k, c.ttc_eye, c.vaccinated_at_birth,
      c.hiv_accepted, c.hiv_result, c.feeding_counseled, c.mother_art_regimen, c.newborn_arv,
      COALESCE(c.delivered_by,
        (SELECT TRIM(CONCAT_WS('' '', prov_pn.given_name, prov_pn.family_name))
           FROM encounter_provider ep
           INNER JOIN provider prov ON prov.provider_id = ep.provider_id
           LEFT JOIN person_name prov_pn ON prov_pn.person_id = prov.person_id AND prov_pn.voided = 0 AND prov_pn.preferred = 1
           WHERE ep.encounter_id = c.encounter_id AND ep.voided = 0
           ORDER BY ep.encounter_provider_id
           LIMIT 1))                                                  AS managed_by,
      c.remark,
      e.date_created,
      IF(e.date_changed IS NULL OR e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created, NULL, e.date_changed) AS date_last_modified,
      0 AS voided
    FROM (
      SELECT
        e.encounter_id,
        e.patient_id,
        MAX(IF(o.concept_id = ', c_delivery_dt, ', o.value_datetime + INTERVAL 3 HOUR, NULL)) AS delivery_datetime,
        MAX(IF(o.concept_id = ', c_delivery_type, ' AND o.value_coded = ', a_svd,       ', _utf8mb4 0xE2889A, NULL)) AS svd,
        MAX(IF(o.concept_id = ', c_delivery_type, ' AND o.value_coded IN (', a_caesarean, ', ', a_caesarean_el, '), _utf8mb4 0xE2889A, NULL)) AS caesarean,
        MAX(IF(o.concept_id = ', c_delivery_type, ' AND o.value_coded IN (', a_vacuum, ', ', a_forceps, '), _utf8mb4 0xE2889A, NULL)) AS forceps_vacuum,
        MAX(IF(o.concept_id = ', c_delivery_type, ' AND o.value_coded = ', a_breech, ', _utf8mb4 0xE2889A, NULL)) AS other_mode,
        NULLIF(TRIM(BOTH '','' FROM CONCAT_WS('','',
          MAX(IF(o.concept_id = ', c_amtsl, ' AND o.value_coded = ', a_oxytocin,    ', ''1'', NULL)),
          MAX(IF(o.concept_id = ', c_amtsl, ' AND o.value_coded = ', a_misoprostol, ', ''2'', NULL)),
          MAX(IF(o.concept_id = ', c_amtsl, ' AND o.value_coded = ', a_ergometrine, ', ''3'', NULL))
        )), '''') AS uterotonic_code,
        MAX(IF(o.concept_id = ', c_amtsl, ' AND o.value_coded = ', a_uter_other, ', _utf8mb4 0xE2889A, NULL)) AS uterotonic_other,
        MAX(IF(o.concept_id = ', c_placenta, ' AND o.value_coded = ', a_cct, ', _utf8mb4 0xE2889A, NULL)) AS cct,
        MAX(IF(o.concept_id = ', c_eclampsia,   ', _utf8mb4 0xE2889A, NULL)) AS eclampsia,
        MAX(IF(o.concept_id = ', c_aph,         ', _utf8mb4 0xE2889A, NULL)) AS aph,
        MAX(IF(o.concept_id = ', c_pph,         ', _utf8mb4 0xE2889A, NULL)) AS pph,
        MAX(IF(o.concept_id IN (', c_prom_sepsis, ', ', c_obstructed, ', ', c_ruptured, '), _utf8mb4 0xE2889A, NULL)) AS other_obstetric,
        MAX(IF(o.concept_id IN (', c_eclampsia, ', ', c_aph, ', ', c_pph, ', ', c_prom_sepsis, ', ', c_obstructed, ', ', c_ruptured, ') AND o.value_coded = ', a_referred, ', _utf8mb4 0xE2889A, NULL)) AS referred,
        MAX(IF(o.concept_id = ', c_outcome, ' AND o.value_coded = ', a_alive, ', _utf8mb4 0xE2889A, NULL)) AS alive,
        TRIM(BOTH '' / '' FROM CONCAT_WS('' / '',
          MAX(IF(o.concept_id = ', c_apgar1, ', FLOOR(o.value_numeric), NULL)),
          MAX(IF(o.concept_id = ', c_apgar5, ', FLOOR(o.value_numeric), NULL))
        )) AS apgar_1_5,
        MAX(IF(o.concept_id = ', c_sex, ' AND o.value_coded = ', a_male,   ', ''M'',
            IF(o.concept_id = ', c_sex, ' AND o.value_coded = ', a_female, ', ''F'', NULL))) AS sex,
        MAX(IF(o.concept_id = ', c_weight, ', FLOOR(o.value_numeric), NULL)) AS weight_grams,
        MAX(IF(o.concept_id = ', c_outcome, ' AND o.value_coded = ', a_fresh_still, ', ''1'',
            IF(o.concept_id = ', c_outcome, ' AND o.value_coded = ', a_macer_still, ', ''2'', NULL))) AS still_birth,
        IF(COUNT(IF(o.concept_id = ', c_outcome, ', 1, NULL)) = 0, NULL,
           COUNT(DISTINCT IF(o.concept_id = ', c_outcome, ' AND o.value_coded = ', a_alive, ',
                             COALESCE(o.obs_group_id, -o.obs_id), NULL))) AS live_birth_count,
        IF(COUNT(IF(o.concept_id = ', c_outcome, ', 1, NULL)) = 0, NULL,
           COUNT(DISTINCT IF(o.concept_id = ', c_outcome, ' AND o.value_coded IN (', a_fresh_still, ', ', a_macer_still, '),
                             COALESCE(o.obs_group_id, -o.obs_id), NULL))) AS still_birth_count,
        MAX(IF(o.concept_id = ', c_enc, ' AND o.value_coded = ', a_vitk, ', _utf8mb4 0xE2889A, NULL)) AS vitamin_k,
        MAX(IF(o.concept_id = ', c_enc, ' AND o.value_coded = ', a_ttc,  ', _utf8mb4 0xE2889A, NULL)) AS ttc_eye,
        NULLIF(TRIM(BOTH '','' FROM CONCAT_WS('','',
          MAX(IF(o.concept_id = ', c_bcg_date,    ' AND o.value_datetime IS NOT NULL, ''1'', NULL)),
          MAX(IF(o.concept_id = ', c_polio0_date, ' AND o.value_datetime IS NOT NULL, ''2'', NULL)),
          MAX(IF(o.concept_id = ', c_enc, ' AND o.value_coded = ', a_hbv, ', ''3'', NULL))
        )), '''') AS vaccinated_at_birth,
        MAX(IF(o.concept_id = ', c_hiv_accepted, ' AND o.value_coded = ', a_yes, ', _utf8mb4 0xE2889A, NULL)) AS hiv_accepted,
        MAX(IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_pos, ', ''P'',
            IF(o.concept_id = ', c_hiv_result, ' AND o.value_coded = ', a_neg, ', ''N'', NULL))) AS hiv_result,
        MAX(IF(o.concept_id = ', c_feeding, ', cn.name, NULL)) AS feeding_counseled,
        MAX(IF(o.concept_id = ', c_arv_mother,  ', o.value_text, NULL)) AS mother_art_regimen,
        MAX(IF(o.concept_id = ', c_arv_newborn, ', o.value_text, NULL)) AS newborn_arv,
        MAX(IF(o.concept_id = ', c_delivered_by, ', o.value_text, NULL)) AS delivered_by,
        MAX(IF(o.concept_id = ', c_remark, ', o.value_text, NULL)) AS remark
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      LEFT JOIN concept_name cn ON cn.concept_id = o.value_coded AND cn.voided = 0 AND cn.locale = ''en'' AND cn.concept_name_type = ''FULLY_SPECIFIED''
      WHERE e.voided = 0
        AND e.form_id = ', c_form, '
        AND e.encounter_id IN (SELECT encounter_id FROM _etl_changed_enc)
        AND EXISTS (SELECT 1 FROM obs dt WHERE dt.encounter_id = e.encounter_id AND dt.concept_id = ', c_delivery_dt, ')
      GROUP BY e.encounter_id, e.patient_id
    ) c
    INNER JOIN encounter e   ON e.encounter_id = c.encounter_id
    INNER JOIN person p      ON p.person_id = c.patient_id AND p.voided = 0
    LEFT JOIN person_name pn ON pn.person_id = c.patient_id AND pn.voided = 0 AND pn.preferred = 1
    LEFT JOIN person_address pa ON pa.person_id = c.patient_id AND pa.voided = 0 AND pa.preferred = 1
  ) AS new_row
  ON DUPLICATE KEY UPDATE
    patient_id          = new_row.patient_id,
    uuid                = new_row.uuid,
    mrn                 = new_row.mrn,
    mother_name         = new_row.mother_name,
    age                 = new_row.age,
    kebele              = new_row.kebele,
    delivery_datetime   = new_row.delivery_datetime,
    svd                 = new_row.svd,
    caesarean           = new_row.caesarean,
    forceps_vacuum      = new_row.forceps_vacuum,
    other_mode          = new_row.other_mode,
    uterotonic_code     = new_row.uterotonic_code,
    uterotonic_other    = new_row.uterotonic_other,
    cct                 = new_row.cct,
    eclampsia           = new_row.eclampsia,
    aph                 = new_row.aph,
    pph                 = new_row.pph,
    other_obstetric     = new_row.other_obstetric,
    referred            = new_row.referred,
    alive               = new_row.alive,
    apgar_1_5           = new_row.apgar_1_5,
    sex                 = new_row.sex,
    weight_grams        = new_row.weight_grams,
    still_birth         = new_row.still_birth,
    live_birth_count    = new_row.live_birth_count,
    still_birth_count   = new_row.still_birth_count,
    vitamin_k           = new_row.vitamin_k,
    ttc_eye             = new_row.ttc_eye,
    vaccinated_at_birth = new_row.vaccinated_at_birth,
    hiv_accepted        = new_row.hiv_accepted,
    hiv_result          = new_row.hiv_result,
    feeding_counseled   = new_row.feeding_counseled,
    mother_art_regimen  = new_row.mother_art_regimen,
    newborn_arv         = new_row.newborn_arv,
    managed_by          = new_row.managed_by,
    remark              = new_row.remark,
    date_created        = new_row.date_created,
    date_last_modified  = new_row.date_last_modified,
    voided              = new_row.voided');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _etl_changed_enc;
  DROP TEMPORARY TABLE IF EXISTS _etl_forms;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_delivery_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed delivery register", CONCAT("Time: ", NOW());
END
