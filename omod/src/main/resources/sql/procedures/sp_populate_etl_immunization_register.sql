CREATE PROCEDURE sp_populate_etl_immunization_register(IN last_sync DATETIME)
BEGIN
  -- Writes into the per-tenant ETL schema CONCAT(DATABASE(), '_etl'). The ETL
  -- target tables are referenced via dynamic SQL because the schema name is
  -- tenant-specific; the raw OpenMRS source tables (encounter, obs, person, …)
  -- stay unqualified and resolve to the connected tenant database.
  DECLARE start_time BIGINT;
  DECLARE rows_affected INT DEFAULT 0;
  DECLARE etl_db VARCHAR(64);
  -- Hepatitis B birth dose concepts. These are NOT part of the coded-vaccine
  -- (984/1410/1418) obs-group model below: the "Routine Immunization Register"
  -- form records them as FLAT obs whose own concept identifies the dose, with
  -- the date in value_datetime and no sequence number. They are resolved by
  -- uuid because they are locally-minted rather than CIEL concepts.
  DECLARE c_hepb_bd_within INT;  -- Hep B birth dose within 24 hours       f1a2b3c4-…
  DECLARE c_hepb_bd_after  INT;  -- Hep B birth dose after 24h, <14 days   a2b3c4d5-…
  -- "Fully Immunized" as RECORDED on the form (coded Yes 1065 / No 1066).
  -- This column used to be DERIVED by testing whether all 12 vaccine date
  -- columns were present, which silently contradicted the clinician: a form
  -- answered Yes still reported No whenever any dose was missing from this
  -- table. The recorded answer is now the only source; it is NULL when the
  -- question was never answered rather than being inferred.
  DECLARE c_fully_immunized INT;  -- Fully Immunized                       3071425c-…
  -- "Protected at Birth" as RECORDED on the form (coded Yes 1065 / No 1066).
  DECLARE c_pab INT;              -- Protected from neonatal tetanus at birth 164826
  -- FDS vaccines offered by the Immunizations widget (answers of concept 984).
  -- Their concept ids differ between tenants, so they are resolved by uuid.
  DECLARE v_bcg     INT;  -- BCG                 14105e13-…
  DECLARE v_bopv    INT;  -- bOPV                8adc3a84-… (dose 1-4 = OPV0-OPV3)
  DECLARE v_penta   INT;  -- Pentavalent         5104a2b3-…
  DECLARE v_pcv     INT;  -- PCV13               56b00f2e-…
  DECLARE v_rota    INT;  -- Rota                daa35a06-…
  DECLARE v_ipv     INT;  -- IPV                 802338ce-…
  DECLARE v_measles INT;  -- Measles             249bf715-…
  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');
  SET start_time = UNIX_TIMESTAMP(NOW(3)) * 1000;
  SELECT "Processing immunization register", CONCAT("Time: ", NOW());

  SELECT concept_id INTO c_hepb_bd_within  FROM concept WHERE uuid = 'f1a2b3c4-d5e6-4f70-8a9b-bcdef0123456' LIMIT 1;
  SELECT concept_id INTO c_hepb_bd_after   FROM concept WHERE uuid = 'a2b3c4d5-e6f7-4801-9b0c-cdef01234567' LIMIT 1;
  SELECT concept_id INTO c_fully_immunized FROM concept WHERE uuid = '3071425c-0415-2345-6789-012345abcdfa' LIMIT 1;
  SELECT concept_id INTO c_pab             FROM concept WHERE uuid = '164826AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1;
  SELECT concept_id INTO v_bcg     FROM concept WHERE uuid = '14105e13-ed04-4d92-b2ee-7a9131bc6da2' LIMIT 1;
  SELECT concept_id INTO v_bopv    FROM concept WHERE uuid = '8adc3a84-35f3-4168-8435-2f29e0dfd71c' LIMIT 1;
  SELECT concept_id INTO v_penta   FROM concept WHERE uuid = '5104a2b3-4be6-4eca-ae31-cac39228b1ef' LIMIT 1;
  SELECT concept_id INTO v_pcv     FROM concept WHERE uuid = '56b00f2e-0108-4d3e-b726-a3c062691da4' LIMIT 1;
  SELECT concept_id INTO v_rota    FROM concept WHERE uuid = 'daa35a06-5d4c-4144-89fb-183ba1d8b571' LIMIT 1;
  SELECT concept_id INTO v_ipv     FROM concept WHERE uuid = '802338ce-717e-4547-857c-b4bb65b34a65' LIMIT 1;
  SELECT concept_id INTO v_measles FROM concept WHERE uuid = '249bf715-1ed8-47fc-873e-160ac8545b1e' LIMIT 1;
  SET v_bcg = IFNULL(v_bcg, 0), v_bopv = IFNULL(v_bopv, 0), v_penta = IFNULL(v_penta, 0),
      v_pcv = IFNULL(v_pcv, 0), v_rota = IFNULL(v_rota, 0), v_ipv = IFNULL(v_ipv, 0),
      v_measles = IFNULL(v_measles, 0);
  -- A tenant whose dictionary lacks these concepts simply gets NULL columns
  -- (IFNULL(...,0) below never matches a real concept_id), so no guard is
  -- needed here — the rest of the register must still build.

  -- Doses come from the patient-chart Immunizations widget, one 1421 obs group
  -- per dose (an encounter may hold several), with members:
  --   concept 984  (IMMUNIZATIONS)      = coded vaccine type
  --   concept 1410 (VACCINATION DATE)   = date of vaccination
  --   concept 1418 (SEQUENCE NUMBER)    = dose number within series
  -- The remaining columns (Hep B birth doses, Fully Immunized, PAB) are flat obs
  -- from the AMPATH "Routine Immunization Register" and related forms.
  -- Register-column vaccines are the v_* concepts above. bOPV doses 1-4 are
  -- OPV0-OPV3 (the widget labels them Dose-0..Dose-3).
  -- Two places below must stay in sync if a vaccine is added: the inner
  -- HAVING vaccine_coded IN (...) filter and the per-column MAX(IF(...))
  -- pivot expressions.
  --
  -- The register row is per-patient, so on an incremental run we must
  -- recompute the full pivot for any patient whose immunization data has
  -- changed (editing a single dose otherwise produces a partial row).

  DROP TEMPORARY TABLE IF EXISTS _imm_affected_patients;
  CREATE TEMPORARY TABLE _imm_affected_patients (patient_id INT(11) PRIMARY KEY);

  INSERT INTO _imm_affected_patients (patient_id)
  SELECT DISTINCT e.patient_id
  FROM encounter e
  INNER JOIN obs o ON o.encounter_id = e.encounter_id
  WHERE (o.concept_id IN (984, 1410, 1418)
         OR o.concept_id IN (IFNULL(c_hepb_bd_within, 0), IFNULL(c_hepb_bd_after, 0),
                             IFNULL(c_fully_immunized, 0), IFNULL(c_pab, 0)))
    AND (last_sync IS NULL
         OR e.date_created  >= last_sync
         OR e.date_changed  >= last_sync
         OR e.date_voided   >= last_sync
         OR o.date_created  >= last_sync
         OR o.date_voided   >= last_sync);

  -- Remove existing register rows for affected patients so the pivot below
  -- rebuilds them in full (avoids partial rows when a single dose is edited).
  SET @s = CONCAT('DELETE r FROM `', etl_db, '`.etl_immunization_register r ',
                  'INNER JOIN _imm_affected_patients a ON a.patient_id = r.patient_id');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- The pivot/INSERT is wrapped in dynamic SQL only to template the ETL target
  -- schema. Note literal single quotes inside are doubled ('') for CONCAT.
  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_immunization_register (
    patient_id, first_encounter_id, uuid, visit_date,
    infant_mrn, infant_name, dob, sex, mother_name, mother_mrn,
    woreda, kebele, house_no,
    bcg_date, opv_0, opv_1, opv_2, opv_3,
    hepb_bd_within_24hr, hepb_bd_after_24hr,
    dpt_hepb_hib_1, dpt_hepb_hib_2, dpt_hepb_hib_3,
    pcv_1, pcv_2, pcv_3, rota_1, rota_2, ipv,
    measles_1, measles_2, fully_immunized, fully_immunized_date, pab,
    date_created, date_last_modified, voided
  )
  SELECT
    agg.patient_id,
    agg.first_encounter_id,
    e.uuid,
    fn_local_date(e.encounter_datetime)                                               AS visit_date,
    hid.identifier                                                           AS infant_mrn,
    TRIM(CONCAT_WS('' '', pn.given_name, pn.middle_name, pn.family_name))     AS infant_name,
    p.birthdate                                                              AS dob,
    p.gender                                                                 AS sex,
    TRIM(CONCAT_WS('' '', mpn.given_name, mpn.middle_name, mpn.family_name))  AS mother_name,
    mhid.identifier                                                          AS mother_mrn,
    pa.address4                                                              AS woreda,
    pa.address5                                                              AS kebele,
    pa.address2                                                              AS house_no,
    agg.bcg_date,
    agg.opv_0, agg.opv_1, agg.opv_2, agg.opv_3,
    agg.hepb_bd_within_24hr, agg.hepb_bd_after_24hr,
    agg.dpt_hepb_hib_1, agg.dpt_hepb_hib_2, agg.dpt_hepb_hib_3,
    agg.pcv_1, agg.pcv_2, agg.pcv_3,
    agg.rota_1, agg.rota_2,
    agg.ipv,
    agg.measles_1, agg.measles_2,
    CASE CAST(SUBSTRING_INDEX(agg.fully_immunized_latest, ''|'', -1) AS UNSIGNED)
      WHEN 1065 THEN ''Yes''
      WHEN 1066 THEN ''No''
      ELSE NULL
    END                                                                      AS fully_immunized,
    fn_local_date(STR_TO_DATE(SUBSTRING_INDEX(agg.fully_immunized_latest, ''|'', 1),
                              ''%Y-%m-%d %H:%i:%s''))                         AS fully_immunized_date,
    CASE agg.pab_coded
      WHEN 1065 THEN ''Yes''
      WHEN 1066 THEN ''No''
      ELSE NULL
    END                                                                      AS pab,
    e.date_created,
    IF((e.date_changed = ''0000-00-00 00:00:00'' OR e.date_changed = e.date_created), NULL, e.date_changed) AS date_last_modified,
    0                                                                        AS voided
  FROM (
    SELECT
      patient_id,
      MIN(encounter_id)                                                       AS first_encounter_id,
      MAX(IF(vaccine_coded = ', v_bcg, '     AND seq = 1, vax_date, NULL))  AS bcg_date,
      MAX(IF(vaccine_coded = ', v_bopv, '    AND seq = 1, vax_date, NULL))  AS opv_0,
      MAX(IF(vaccine_coded = ', v_bopv, '    AND seq = 2, vax_date, NULL))  AS opv_1,
      MAX(IF(vaccine_coded = ', v_bopv, '    AND seq = 3, vax_date, NULL))  AS opv_2,
      MAX(IF(vaccine_coded = ', v_bopv, '    AND seq = 4, vax_date, NULL))  AS opv_3,
      MAX(IF(vaccine_coded = ', v_penta, '   AND seq = 1, vax_date, NULL))  AS dpt_hepb_hib_1,
      MAX(IF(vaccine_coded = ', v_penta, '   AND seq = 2, vax_date, NULL))  AS dpt_hepb_hib_2,
      MAX(IF(vaccine_coded = ', v_penta, '   AND seq = 3, vax_date, NULL))  AS dpt_hepb_hib_3,
      MAX(IF(vaccine_coded = ', v_pcv, '     AND seq = 1, vax_date, NULL))  AS pcv_1,
      MAX(IF(vaccine_coded = ', v_pcv, '     AND seq = 2, vax_date, NULL))  AS pcv_2,
      MAX(IF(vaccine_coded = ', v_pcv, '     AND seq = 3, vax_date, NULL))  AS pcv_3,
      MAX(IF(vaccine_coded = ', v_rota, '    AND seq = 1, vax_date, NULL))  AS rota_1,
      MAX(IF(vaccine_coded = ', v_rota, '    AND seq = 2, vax_date, NULL))  AS rota_2,
      MAX(IF(vaccine_coded = ', v_ipv, '     AND seq = 1, vax_date, NULL))  AS ipv,
      MAX(IF(vaccine_coded = ', v_measles, ' AND seq = 1, vax_date, NULL))  AS measles_1,
      MAX(IF(vaccine_coded = ', v_measles, ' AND seq = 2, vax_date, NULL))  AS measles_2,
      MAX(hepb_bd_within_24hr)                                                AS hepb_bd_within_24hr,
      MAX(hepb_bd_after_24hr)                                                 AS hepb_bd_after_24hr,
      -- The latest recorded answer, as "<encounter datetime>|<answer concept>".
      MAX(IF(fully_immunized_coded IS NULL, NULL,
             CONCAT(DATE_FORMAT(encounter_datetime, ''%Y-%m-%d %H:%i:%s''), ''|'', fully_immunized_coded))) AS fully_immunized_latest,
      MAX(pab_coded)                                                          AS pab_coded
    FROM (
      SELECT
        e.patient_id,
        e.encounter_id,
        MAX(e.encounter_datetime)                                     AS encounter_datetime,
        MAX(IF(o.concept_id = 984,  o.value_coded,             NULL)) AS vaccine_coded,
        MAX(IF(o.concept_id = 1410, fn_local_date(o.value_datetime),    NULL)) AS vax_date,
        MAX(IF(o.concept_id = 1418, o.value_numeric,           NULL)) AS seq,
        -- Flat-obs Hep B birth doses, carried per encounter alongside the
        -- coded-vaccine columns. They are kept SEPARATE from vaccine_coded/
        -- vax_date because the HAVING below only admits the coded-vaccine
        -- model; folding them in there would drop them.
        MAX(IF(o.concept_id = ', IFNULL(c_hepb_bd_within, 0), ', fn_local_date(o.value_datetime), NULL)) AS hepb_bd_within_24hr,
        MAX(IF(o.concept_id = ', IFNULL(c_hepb_bd_after, 0),  ', fn_local_date(o.value_datetime), NULL)) AS hepb_bd_after_24hr,
        -- recorded Yes/No answer, carried per encounter like the flat dates above
        MAX(IF(o.concept_id = ', IFNULL(c_fully_immunized, 0), ', o.value_coded,          NULL)) AS fully_immunized_coded,
        MAX(IF(o.concept_id = ', IFNULL(c_pab, 0), ', o.value_coded,          NULL)) AS pab_coded
      FROM encounter e
      INNER JOIN obs o ON o.encounter_id = e.encounter_id AND o.voided = 0
      WHERE e.voided = 0
        AND (o.concept_id IN (984, 1410, 1418)
             OR o.concept_id IN (', IFNULL(c_hepb_bd_within, 0), ', ', IFNULL(c_hepb_bd_after, 0), ',
                                 ', IFNULL(c_fully_immunized, 0), ', ', IFNULL(c_pab, 0), '))
        AND e.patient_id IN (SELECT patient_id FROM _imm_affected_patients)
      -- One row per dose group: the widget can save several doses in one
      -- encounter, each as its own 1421 obs group. Flat obs have no group.
      GROUP BY e.patient_id, e.encounter_id, o.obs_group_id
      HAVING (vaccine_coded IN (', v_bcg, ', ', v_bopv, ', ', v_penta, ', ', v_pcv, ', ',
                                v_rota, ', ', v_ipv, ', ', v_measles, ') AND vax_date IS NOT NULL)
          OR hepb_bd_within_24hr IS NOT NULL
          OR hepb_bd_after_24hr  IS NOT NULL
          OR fully_immunized_coded IS NOT NULL
          OR pab_coded IS NOT NULL
    ) doses
    GROUP BY patient_id
    HAVING bcg_date IS NOT NULL OR opv_0 IS NOT NULL OR opv_1 IS NOT NULL
        OR opv_2 IS NOT NULL OR opv_3 IS NOT NULL
        OR dpt_hepb_hib_1 IS NOT NULL OR dpt_hepb_hib_2 IS NOT NULL OR dpt_hepb_hib_3 IS NOT NULL
        OR pcv_1 IS NOT NULL OR pcv_2 IS NOT NULL OR pcv_3 IS NOT NULL
        OR rota_1 IS NOT NULL OR rota_2 IS NOT NULL OR ipv IS NOT NULL
        OR measles_1 IS NOT NULL OR measles_2 IS NOT NULL
        OR hepb_bd_within_24hr IS NOT NULL OR hepb_bd_after_24hr IS NOT NULL
        OR fully_immunized_latest IS NOT NULL
        OR pab_coded IS NOT NULL
  ) agg
  INNER JOIN encounter e   ON e.encounter_id = agg.first_encounter_id
  INNER JOIN person p      ON p.person_id = agg.patient_id AND p.voided = 0
  -- Every demographic lookup is collapsed to AT MOST ONE ROW PER PERSON. A
  -- person can have several non-voided rows even with preferred = 1 (observed
  -- in live data), and a plain LEFT JOIN then fans out and duplicates the
  -- register row, violating the patient_id primary key.
  LEFT JOIN person_name pn
    ON pn.person_name_id = (SELECT pn2.person_name_id FROM person_name pn2
                            WHERE pn2.person_id = agg.patient_id AND pn2.voided = 0
                            ORDER BY pn2.preferred DESC, pn2.person_name_id LIMIT 1)
  LEFT JOIN patient_identifier hid
    ON hid.patient_identifier_id = (SELECT hid2.patient_identifier_id FROM patient_identifier hid2
                                    WHERE hid2.patient_id = agg.patient_id AND hid2.voided = 0
                                      AND hid2.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
                                    ORDER BY hid2.preferred DESC, hid2.patient_identifier_id LIMIT 1)
  LEFT JOIN relationship rel
    ON rel.relationship_id = (SELECT rel2.relationship_id FROM relationship rel2
                              WHERE rel2.person_b = agg.patient_id AND rel2.relationship = 3
                                AND rel2.voided = 0
                              ORDER BY rel2.relationship_id LIMIT 1)
  LEFT JOIN person_name mpn
    ON mpn.person_name_id = (SELECT mpn2.person_name_id FROM person_name mpn2
                             WHERE mpn2.person_id = rel.person_a AND mpn2.voided = 0
                             ORDER BY mpn2.preferred DESC, mpn2.person_name_id LIMIT 1)
  LEFT JOIN patient_identifier mhid
    ON mhid.patient_identifier_id = (SELECT mhid2.patient_identifier_id FROM patient_identifier mhid2
                                     WHERE mhid2.patient_id = rel.person_a AND mhid2.voided = 0
                                       AND mhid2.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type WHERE uuid = ''cce42242-9e55-40a6-8739-1e6be1369bbe'' LIMIT 1)
                                     ORDER BY mhid2.preferred DESC, mhid2.patient_identifier_id LIMIT 1)
  LEFT JOIN person_address pa
    ON pa.person_address_id = (SELECT pa2.person_address_id FROM person_address pa2
                               WHERE pa2.person_id = agg.patient_id AND pa2.voided = 0
                               ORDER BY pa2.preferred DESC, pa2.person_address_id LIMIT 1)');
  PREPARE st FROM @s; EXECUTE st;
  SET rows_affected = ROW_COUNT();
  DEALLOCATE PREPARE st;

  DROP TEMPORARY TABLE IF EXISTS _imm_affected_patients;

  SET @s = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (''etl_immunization_register'', ''success'', NOW(), ',
    (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ', rows_affected, ') ',
    'ON DUPLICATE KEY UPDATE sync_status = ''success'', last_sync = NOW(), ',
    'duration_ms = ', (UNIX_TIMESTAMP(NOW(3)) * 1000) - start_time, ', ',
    'records_processed = ', rows_affected, ', message = NULL');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "Completed immunization register", CONCAT("Time: ", NOW());
END
