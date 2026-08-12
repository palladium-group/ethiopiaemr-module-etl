-- ---------------------------------------------------------------------------
-- Test data for the GMP and <5 years Nutrition Screening Register
-- (sp_populate_etl_gmp_register).
--
-- Creates three under-five children on the "Nutrition" form with visits spread
-- across several Ethiopian-calendar months so the month-grid slotting and the
-- Year 1 / Year 2 banding can be verified:
--
--   * child A (person 990001) - 3 visits in the SAME EC year (Year 1),
--     in three different EC months; also has a second visit inside ONE of
--     those months, so the "latest visit in the slot wins" rule is exercised.
--   * child B (person 990002) - visits in TWO consecutive EC years, so both
--     the Year 1 and Year 2 bands are populated.
--   * child C (person 990003) - a visit OUTSIDE the two-year window relative
--     to their own first visit, which must NOT be slotted.
--
-- Ages are chosen so every child is under 5 at every visit; child A is under
-- 2 throughout so the GMP (under-2) block is populated for them.
--
-- Idempotent: re-running deletes and recreates the same fixed ids.
-- ---------------------------------------------------------------------------

SET @form_nut  = (SELECT form_id FROM form WHERE uuid = 'd2e964c9-c546-4444-8fca-5179a22c8b31' LIMIT 1);
SET @enc_type  = (SELECT encounter_type_id FROM encounter_type LIMIT 1);
SET @loc       = (SELECT location_id FROM location LIMIT 1);
SET @creator   = 1;
SET @idtype    = (SELECT patient_identifier_type_id FROM patient_identifier_type
                  WHERE uuid = 'cce42242-9e55-40a6-8739-1e6be1369bbe' LIMIT 1);

SET @c_weight  = (SELECT concept_id FROM concept WHERE uuid = '5089AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1);
SET @c_bf6m    = (SELECT concept_id FROM concept WHERE uuid = '36d82355-9c8b-495f-aab9-186a7af90537' LIMIT 1);
SET @a_yes     = (SELECT concept_id FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' LIMIT 1);

-- Clean up any previous run.
DELETE FROM obs                WHERE obs_id        BETWEEN 990001 AND 990099;
DELETE FROM encounter          WHERE encounter_id  BETWEEN 990001 AND 990099;
DELETE FROM patient_identifier WHERE patient_id    BETWEEN 990001 AND 990003;
DELETE FROM patient            WHERE patient_id    BETWEEN 990001 AND 990003;
DELETE FROM person_name        WHERE person_id     BETWEEN 990001 AND 990003;
DELETE FROM person             WHERE person_id     BETWEEN 990001 AND 990003;

-- --- people -----------------------------------------------------------------
-- Birthdates put each child comfortably under five for all of their visits.
INSERT INTO person (person_id, gender, birthdate, creator, date_created, uuid, voided) VALUES
  (990001, 'M', '2025-01-15', @creator, NOW(), 'aaaa0001-0000-4000-8000-00000000gmp1', 0),
  (990002, 'F', '2023-03-20', @creator, NOW(), 'aaaa0002-0000-4000-8000-00000000gmp2', 0),
  (990003, 'M', '2023-06-10', @creator, NOW(), 'aaaa0003-0000-4000-8000-00000000gmp3', 0);

INSERT INTO person_name (person_id, preferred, given_name, family_name, creator, date_created, uuid, voided) VALUES
  (990001, 1, 'Abel',  'Tesfaye', @creator, NOW(), 'bbbb0001-0000-4000-8000-00000000gmp1', 0),
  (990002, 1, 'Bethel','Kebede',  @creator, NOW(), 'bbbb0002-0000-4000-8000-00000000gmp2', 0),
  (990003, 1, 'Caleb', 'Alemu',   @creator, NOW(), 'bbbb0003-0000-4000-8000-00000000gmp3', 0);

INSERT INTO patient (patient_id, creator, date_created, voided) VALUES
  (990001, @creator, NOW(), 0),
  (990002, @creator, NOW(), 0),
  (990003, @creator, NOW(), 0);

INSERT INTO patient_identifier (patient_id, identifier, identifier_type, location_id, preferred, creator, date_created, uuid, voided) VALUES
  (990001, 'GMP0000001', @idtype, @loc, 1, @creator, NOW(), 'cccc0001-0000-4000-8000-00000000gmp1', 0),
  (990002, 'GMP0000002', @idtype, @loc, 1, @creator, NOW(), 'cccc0002-0000-4000-8000-00000000gmp2', 0),
  (990003, 'GMP0000003', @idtype, @loc, 1, @creator, NOW(), 'cccc0003-0000-4000-8000-00000000gmp3', 0);

-- --- encounters -------------------------------------------------------------
-- Child A: 2025-09-20, 2025-10-25, 2025-10-28 (same EC month as the previous
-- visit - the later one must win the slot) and 2025-11-30. All in one EC year.
-- Child B: 2024-09-15 (Year 1) and 2025-09-15 (Year 2).
-- Child C: 2024-01-10 (first visit, Year 1) and 2026-07-01, which is more than
-- two EC years later and therefore must not be slotted.
INSERT INTO encounter (encounter_id, encounter_type, patient_id, location_id, form_id, encounter_datetime, creator, date_created, uuid, voided) VALUES
  (990001, @enc_type, 990001, @loc, @form_nut, '2025-09-20 09:00:00', @creator, NOW(), 'dddd0001-0000-4000-8000-00000000gmp1', 0),
  (990002, @enc_type, 990001, @loc, @form_nut, '2025-10-25 09:00:00', @creator, NOW(), 'dddd0002-0000-4000-8000-00000000gmp2', 0),
  (990003, @enc_type, 990001, @loc, @form_nut, '2025-10-28 09:00:00', @creator, NOW(), 'dddd0003-0000-4000-8000-00000000gmp3', 0),
  (990004, @enc_type, 990001, @loc, @form_nut, '2025-11-30 09:00:00', @creator, NOW(), 'dddd0004-0000-4000-8000-00000000gmp4', 0),
  (990005, @enc_type, 990002, @loc, @form_nut, '2024-09-15 09:00:00', @creator, NOW(), 'dddd0005-0000-4000-8000-00000000gmp5', 0),
  (990006, @enc_type, 990002, @loc, @form_nut, '2025-09-15 09:00:00', @creator, NOW(), 'dddd0006-0000-4000-8000-00000000gmp6', 0),
  (990007, @enc_type, 990003, @loc, @form_nut, '2024-01-10 09:00:00', @creator, NOW(), 'dddd0007-0000-4000-8000-00000000gmp7', 0),
  (990008, @enc_type, 990003, @loc, @form_nut, '2026-07-01 09:00:00', @creator, NOW(), 'dddd0008-0000-4000-8000-00000000gmp8', 0);

-- --- obs --------------------------------------------------------------------
-- Weight on every visit (drives both the GMP and the screening payloads), and
-- a breastfeeding-counselling tick on two of child A's visits so the TAAC
-- block is populated.
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_numeric, creator, date_created, uuid, voided) VALUES
  (990001, 990001, @c_weight, 990001, '2025-09-20 09:00:00',  7.2, @creator, NOW(), 'eeee0001-0000-4000-8000-00000000gmp1', 0),
  (990002, 990001, @c_weight, 990002, '2025-10-25 09:00:00',  7.6, @creator, NOW(), 'eeee0002-0000-4000-8000-00000000gmp2', 0),
  (990003, 990001, @c_weight, 990003, '2025-10-28 09:00:00',  7.9, @creator, NOW(), 'eeee0003-0000-4000-8000-00000000gmp3', 0),
  (990004, 990001, @c_weight, 990004, '2025-11-30 09:00:00',  8.3, @creator, NOW(), 'eeee0004-0000-4000-8000-00000000gmp4', 0),
  (990005, 990002, @c_weight, 990005, '2024-09-15 09:00:00', 11.0, @creator, NOW(), 'eeee0005-0000-4000-8000-00000000gmp5', 0),
  (990006, 990002, @c_weight, 990006, '2025-09-15 09:00:00', 13.4, @creator, NOW(), 'eeee0006-0000-4000-8000-00000000gmp6', 0),
  (990007, 990003, @c_weight, 990007, '2024-01-10 09:00:00',  9.1, @creator, NOW(), 'eeee0007-0000-4000-8000-00000000gmp7', 0),
  (990008, 990003, @c_weight, 990008, '2026-07-01 09:00:00', 14.2, @creator, NOW(), 'eeee0008-0000-4000-8000-00000000gmp8', 0);

INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, creator, date_created, uuid, voided) VALUES
  (990020, 990001, @c_bf6m, 990001, '2025-09-20 09:00:00', @a_yes, @creator, NOW(), 'eeee0020-0000-4000-8000-0000000gmp20', 0),
  (990021, 990001, @c_bf6m, 990004, '2025-11-30 09:00:00', @a_yes, @creator, NOW(), 'eeee0021-0000-4000-8000-0000000gmp21', 0);
