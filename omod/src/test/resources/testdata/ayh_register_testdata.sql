-- ============================================================================
-- Test data for the Integrated Adolescent and Youth Health (AYH) Register.
--
-- Exercises the specific behaviours of sp_populate_etl_ayh_register:
--   T1  FP encounter, age 17     -> FP columns, marital S, new acceptor, MaC
--   T2  CAC encounter, age 22    -> CAC columns; Reactive -> 'P' (CAC vocab),
--                                   PAC obsGroup presence -> tick, OC via the
--                                   CAC-specific uuid 159783 -> same 'OC' code
--   T3  Safe Abortion, age 25    -> SAC contraceptive + Remarks(161011)
--   T4  SAME patient as T1, CAC same day -> must produce a SECOND row
--                                   (row-per-encounter, no blending)
--   T5  Age 9  (boundary, below)  -> must be EXCLUDED
--   T6  Age 30 (boundary, above)  -> must be EXCLUDED
--   T7  Age 10 (boundary, lower)  -> must be INCLUDED
--   T8  NULL birthdate            -> must be EXCLUDED
--   T9  Voided encounter, age 19  -> must be EXCLUDED
--   T10 FP multi-select contraceptive (2 obs) -> joined 'Inj/MaC'
--
-- All ids are in a reserved high range (person 900001+, encounter 900001+)
-- so the data is trivially identifiable and removable.
-- ============================================================================

SET @mrn_type = 36;   -- MRN identifier type
SET @etype    = 3;    -- Consultation
SET @loc      = 1;
SET @creator  = 1;
SET @prov     = 1;

SET @f_fp  = 7;   -- Family Planning Register
SET @f_cac = 58;  -- Comprehensive Abortion Care
SET @f_sac = 95;  -- Safe Abortion

-- ---------------------------------------------------------------- people ---
INSERT INTO person (person_id, gender, birthdate, dead, creator, date_created, voided, uuid) VALUES
 (900001,'F','2008-06-15',0,@creator,NOW(),0,'a9000001-0000-4000-8000-000000000001'),
 (900002,'F','2003-03-10',0,@creator,NOW(),0,'a9000002-0000-4000-8000-000000000002'),
 (900003,'F','2000-01-20',0,@creator,NOW(),0,'a9000003-0000-4000-8000-000000000003'),
 (900005,'F','2016-05-01',0,@creator,NOW(),0,'a9000005-0000-4000-8000-000000000005'),
 (900006,'M','1995-07-01',0,@creator,NOW(),0,'a9000006-0000-4000-8000-000000000006'),
 (900007,'M','2015-08-20',0,@creator,NOW(),0,'a9000007-0000-4000-8000-000000000007'),
 (900008,'F',NULL,        0,@creator,NOW(),0,'a9000008-0000-4000-8000-000000000008'),
 (900009,'F','2006-09-09',0,@creator,NOW(),0,'a9000009-0000-4000-8000-000000000009'),
 (900010,'F','2004-11-11',0,@creator,NOW(),0,'a9000010-0000-4000-8000-000000000010');

INSERT INTO patient (patient_id, creator, date_created, voided) VALUES
 (900001,@creator,NOW(),0),(900002,@creator,NOW(),0),(900003,@creator,NOW(),0),
 (900005,@creator,NOW(),0),(900006,@creator,NOW(),0),(900007,@creator,NOW(),0),
 (900008,@creator,NOW(),0),(900009,@creator,NOW(),0),(900010,@creator,NOW(),0);

INSERT INTO person_name (person_name_id, person_id, preferred, given_name, middle_name, family_name, creator, date_created, voided, uuid) VALUES
 (900001,900001,1,'Hanan','Test','Adolescent',@creator,NOW(),0,'b9000001-0000-4000-8000-000000000001'),
 (900002,900002,1,'Bethel','Test','Youth',     @creator,NOW(),0,'b9000002-0000-4000-8000-000000000002'),
 (900003,900003,1,'Sara','Test','Sac',         @creator,NOW(),0,'b9000003-0000-4000-8000-000000000003'),
 (900005,900005,1,'TooYoung','Test','Nine',    @creator,NOW(),0,'b9000005-0000-4000-8000-000000000005'),
 (900006,900006,1,'TooOld','Test','Thirty',    @creator,NOW(),0,'b9000006-0000-4000-8000-000000000006'),
 (900007,900007,1,'Boundary','Test','Ten',     @creator,NOW(),0,'b9000007-0000-4000-8000-000000000007'),
 (900008,900008,1,'NoDob','Test','Unknown',    @creator,NOW(),0,'b9000008-0000-4000-8000-000000000008'),
 (900009,900009,1,'Voided','Test','Encounter', @creator,NOW(),0,'b9000009-0000-4000-8000-000000000009'),
 (900010,900010,1,'Multi','Test','Method',     @creator,NOW(),0,'b9000010-0000-4000-8000-000000000010');

INSERT INTO patient_identifier (patient_identifier_id, patient_id, identifier, identifier_type, preferred, location_id, creator, date_created, voided, uuid) VALUES
 (900001,900001,'AYH-0001',@mrn_type,1,@loc,@creator,NOW(),0,'c9000001-0000-4000-8000-000000000001'),
 (900002,900002,'AYH-0002',@mrn_type,1,@loc,@creator,NOW(),0,'c9000002-0000-4000-8000-000000000002'),
 (900003,900003,'AYH-0003',@mrn_type,1,@loc,@creator,NOW(),0,'c9000003-0000-4000-8000-000000000003'),
 (900007,900007,'AYH-0007',@mrn_type,1,@loc,@creator,NOW(),0,'c9000007-0000-4000-8000-000000000007'),
 (900010,900010,'AYH-0010',@mrn_type,1,@loc,@creator,NOW(),0,'c9000010-0000-4000-8000-000000000010');

-- ----------------------------------------------------------- encounters ---
-- visit dates chosen so ages land exactly on the intended boundaries
INSERT INTO encounter (encounter_id, encounter_type, patient_id, location_id, form_id, encounter_datetime, creator, date_created, voided, uuid) VALUES
 (900001,@etype,900001,@loc,@f_fp, '2026-01-15 09:00:00',@creator,NOW(),0,'e9000001-0000-4000-8000-000000000001'), -- T1 age 17 FP
 (900002,@etype,900002,@loc,@f_cac,'2026-01-16 10:00:00',@creator,NOW(),0,'e9000002-0000-4000-8000-000000000002'), -- T2 age 22 CAC
 (900003,@etype,900003,@loc,@f_sac,'2026-01-17 11:00:00',@creator,NOW(),0,'e9000003-0000-4000-8000-000000000003'), -- T3 age 25 SAC
 (900004,@etype,900001,@loc,@f_cac,'2026-01-15 14:00:00',@creator,NOW(),0,'e9000004-0000-4000-8000-000000000004'), -- T4 same pt+day, CAC
 (900005,@etype,900005,@loc,@f_fp, '2026-01-18 09:00:00',@creator,NOW(),0,'e9000005-0000-4000-8000-000000000005'), -- T5 age 9  EXCLUDE
 (900006,@etype,900006,@loc,@f_fp, '2026-01-18 09:00:00',@creator,NOW(),0,'e9000006-0000-4000-8000-000000000006'), -- T6 age 30 EXCLUDE
 (900007,@etype,900007,@loc,@f_fp, '2026-01-18 09:00:00',@creator,NOW(),0,'e9000007-0000-4000-8000-000000000007'), -- T7 age 10 INCLUDE
 (900008,@etype,900008,@loc,@f_fp, '2026-01-18 09:00:00',@creator,NOW(),0,'e9000008-0000-4000-8000-000000000008'), -- T8 no dob EXCLUDE
 (900009,@etype,900009,@loc,@f_fp, '2026-01-19 09:00:00',@creator,NOW(),1,'e9000009-0000-4000-8000-000000000009'), -- T9 VOIDED
 (900010,@etype,900010,@loc,@f_fp, '2026-01-20 09:00:00',@creator,NOW(),0,'e9000010-0000-4000-8000-000000000010'); -- T10 multi-method

INSERT INTO encounter_provider (encounter_id, provider_id, encounter_role_id, creator, date_created, voided, uuid) VALUES
 (900001,@prov,2,@creator,NOW(),0,'f9000001-0000-4000-8000-000000000001'),
 (900002,@prov,2,@creator,NOW(),0,'f9000002-0000-4000-8000-000000000002'),
 (900003,@prov,2,@creator,NOW(),0,'f9000003-0000-4000-8000-000000000003');

-- ------------------------------------------------------------------ obs ---
-- T1: FP, age 17 -> marital Never married(S), HIV performed Yes, result Negative(N),
--     target Sex worker(A), User Type New(new acceptor), Male condom(MaC), remark
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900101,900001,1054,   900001,'2026-01-15 09:00:00',1057,   NULL,@creator,NOW(),0,'09000101-0000-4000-8000-000000000101'),
 (900102,900001,164401, 900001,'2026-01-15 09:00:00',1065,   NULL,@creator,NOW(),0,'09000102-0000-4000-8000-000000000102'),
 (900103,900001,1396,   900001,'2026-01-15 09:00:00',664,    NULL,@creator,NOW(),0,'09000103-0000-4000-8000-000000000103'),
 (900104,900001,2033222,900001,'2026-01-15 09:00:00',160579, NULL,@creator,NOW(),0,'09000104-0000-4000-8000-000000000104'),
 (900105,900001,2033221,900001,'2026-01-15 09:00:00',2032992,NULL,@creator,NOW(),0,'09000105-0000-4000-8000-000000000105'),
 (900106,900001,374,    900001,'2026-01-15 09:00:00',164813, NULL,@creator,NOW(),0,'09000106-0000-4000-8000-000000000106'),
 (900107,900001,160632, 900001,'2026-01-15 09:00:00',NULL,'FP visit remark',@creator,NOW(),0,'09000107-0000-4000-8000-000000000107');

-- T2: CAC, age 22 -> HIV accepted Yes, result Reactive -> 'P', linked ART Yes,
--     target Long distance driver(B), Repeat acceptor Yes, OC via CAC uuid 159783,
--     Safe abortion Yes, PAC obsGroup present -> tick
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900201,900002,2034056,900002,'2026-01-16 10:00:00',1065,   NULL,@creator,NOW(),0,'09000201-0000-4000-8000-000000000201'),
 (900202,900002,2034057,900002,'2026-01-16 10:00:00',1228,   NULL,@creator,NOW(),0,'09000202-0000-4000-8000-000000000202'),
 (900203,900002,2034058,900002,'2026-01-16 10:00:00',1065,   NULL,@creator,NOW(),0,'09000203-0000-4000-8000-000000000203'),
 (900205,900002,2034054,900002,'2026-01-16 10:00:00',1065,   NULL,@creator,NOW(),0,'09000205-0000-4000-8000-000000000205'),
 (900206,900002,2034055,900002,'2026-01-16 10:00:00',159783, NULL,@creator,NOW(),0,'09000206-0000-4000-8000-000000000206'),
 (900207,900002,2034045,900002,'2026-01-16 10:00:00',1065,   NULL,@creator,NOW(),0,'09000207-0000-4000-8000-000000000207'),
 (900208,900002,2034041,900002,'2026-01-16 10:00:00',NULL,   NULL,@creator,NOW(),0,'09000208-0000-4000-8000-000000000208'),
 (900209,900002,160632, 900002,'2026-01-16 10:00:00',NULL,'CAC visit remark',@creator,NOW(),0,'09000209-0000-4000-8000-000000000209');

-- T3: Safe Abortion, age 26 -> contraceptive via 374 (Injectable), Remarks via 161011
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900301,900003,374,   900003,'2026-01-17 11:00:00',5279,NULL,@creator,NOW(),0,'09000301-0000-4000-8000-000000000301'),
 (900302,900003,161011,900003,'2026-01-17 11:00:00',NULL,'SAC remarks text',@creator,NOW(),0,'09000302-0000-4000-8000-000000000302');

-- T4: same patient as T1, CAC same day -> second row, safe abortion only
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900401,900001,2034045,900004,'2026-01-15 14:00:00',1065,NULL,@creator,NOW(),0,'09000401-0000-4000-8000-000000000401');

-- T5/T6/T7/T8: minimal FP obs so the encounter has content
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900501,900005,1054,900005,'2026-01-18 09:00:00',1057,NULL,@creator,NOW(),0,'09000501-0000-4000-8000-000000000501'),
 (900601,900006,1054,900006,'2026-01-18 09:00:00',5555,NULL,@creator,NOW(),0,'09000601-0000-4000-8000-000000000601'),
 (900701,900007,1054,900007,'2026-01-18 09:00:00',1057,NULL,@creator,NOW(),0,'09000701-0000-4000-8000-000000000701'),
 (900801,900008,1054,900008,'2026-01-18 09:00:00',1057,NULL,@creator,NOW(),0,'09000801-0000-4000-8000-000000000801');

-- T9: voided encounter's obs (also voided)
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (900901,900009,1054,900009,'2026-01-19 09:00:00',1058,NULL,@creator,NOW(),1,'09000901-0000-4000-8000-000000000901');

-- T10: FP with TWO contraceptive obs -> GROUP_CONCAT joins them
INSERT INTO obs (obs_id, person_id, concept_id, encounter_id, obs_datetime, value_coded, value_text, creator, date_created, voided, uuid) VALUES
 (901001,900010,374,900010,'2026-01-20 09:00:00',5279,  NULL,@creator,NOW(),0,'09001001-0000-4000-8000-000001001'),
 (901002,900010,374,900010,'2026-01-20 09:00:00',164813,NULL,@creator,NOW(),0,'09001002-0000-4000-8000-000001002'),
 (901003,900010,1054,900010,'2026-01-20 09:00:00',1059, NULL,@creator,NOW(),0,'09001003-0000-4000-8000-000001003');

-- ============================================================================
-- Cleanup (run to remove all test data):
--
--   DELETE FROM obs                WHERE obs_id                BETWEEN 900101 AND 901003;
--   DELETE FROM encounter_provider WHERE encounter_id          BETWEEN 900001 AND 900010;
--   DELETE FROM encounter          WHERE encounter_id          BETWEEN 900001 AND 900010;
--   DELETE FROM patient_identifier WHERE patient_identifier_id  BETWEEN 900001 AND 900010;
--   DELETE FROM person_name        WHERE person_name_id        BETWEEN 900001 AND 900010;
--   DELETE FROM patient            WHERE patient_id            BETWEEN 900001 AND 900010;
--   DELETE FROM person             WHERE person_id             BETWEEN 900001 AND 900010;
--   DELETE FROM <db>_etl.etl_ayh_register WHERE encounter_id   BETWEEN 900001 AND 900010;
--
-- NOTE: form_id / concept_id / encounter_type / identifier_type values at the
-- top are resolved for the openmrs_adama dev tenant. Re-resolve them by uuid
-- before running against a different database.
-- ============================================================================
