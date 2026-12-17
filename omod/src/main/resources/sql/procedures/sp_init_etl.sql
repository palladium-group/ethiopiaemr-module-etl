-- -----------------------------------------------------------------------
-- sp_init_etl
-- -----------------------------------------------------------------------
-- Per-tenant ETL schema bootstrap.
--
-- The ETL flat tables used to live in a single, globally-named
-- `ethiopiaemr_etl` schema. Because every tenant runs this module on its own
-- OpenMRS connection but wrote into that one shared schema, a sync (or a
-- recreate, which DROPs/TRUNCATEs) by one tenant overwrote every other
-- tenant's data.
--
-- This procedure derives a tenant-specific ETL schema name as
-- CONCAT(DATABASE(), '_etl') — e.g. openmrs_adama -> openmrs_adama_etl — and
-- creates the schema, the flat tables, and applies the idempotent column
-- migrations there. DATABASE() resolves to the tenant's connected OpenMRS
-- schema, so each tenant self-isolates with no per-tenant configuration.
--
-- It is safe to call repeatedly (idempotent): the activator calls it on
-- module startup, and sp_recreate_all_etl calls it before rebuilding. The
-- CREATE TABLE IF NOT EXISTS below carries the full current column set, so a
-- fresh tenant gets every column and a re-run is a no-op.
-- All statements are built dynamically because MySQL does not allow a schema
-- name to be parameterized in a static statement.
-- -----------------------------------------------------------------------
CREATE PROCEDURE sp_init_etl()
BEGIN
  DECLARE etl_db VARCHAR(64);
  SET SESSION sql_mode = '';
  SET FOREIGN_KEY_CHECKS = 0;

  SET etl_db = CONCAT(DATABASE(), '_etl');

  -- 1. Create the per-tenant ETL schema --------------------------------
  SET @s = CONCAT('CREATE DATABASE IF NOT EXISTS `', etl_db,
                  '` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 2. etl_sync_log ----------------------------------------------------
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_sync_log (',
    'id                INT(11)      NOT NULL AUTO_INCREMENT PRIMARY KEY,',
    'table_name        VARCHAR(100) NOT NULL,',
    'sync_status       VARCHAR(20)  NOT NULL DEFAULT ''success'',',
    'last_sync         DATETIME     NOT NULL,',
    'duration_ms       INT(11)      DEFAULT NULL,',
    'records_processed INT(11)      DEFAULT NULL,',
    'message           VARCHAR(500) DEFAULT NULL,',
    'UNIQUE KEY uq_sync_table (table_name))');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Adds message (why a table was not loaded) to a sync log created before it
  -- existed.
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = etl_db AND table_name = 'etl_sync_log'
                   AND column_name = 'message') THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_sync_log ',
                    'ADD COLUMN message VARCHAR(500) DEFAULT NULL AFTER records_processed');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- 3. etl_immunization_register (full current shape) ------------------
  --    Created in full here so fresh tenants get every column; the
  --    ADD COLUMN block below migrates pre-existing per-tenant schemas.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_immunization_register (',
    'patient_id          INT(11)      NOT NULL PRIMARY KEY,',
    'first_encounter_id  INT(11),',
    'uuid                CHAR(38),',
    'visit_date          DATE,',
    'infant_mrn          VARCHAR(50),',
    'infant_name         VARCHAR(255),',
    'dob                 DATE,',
    'sex                 VARCHAR(10),',
    'mother_name         VARCHAR(255),',
    'mother_mrn          VARCHAR(50)  DEFAULT NULL,',
    'woreda              VARCHAR(255) DEFAULT NULL,',
    'kebele              VARCHAR(255) DEFAULT NULL,',
    'gott                VARCHAR(100) DEFAULT NULL,',
    'house_no            VARCHAR(100) DEFAULT NULL,',
    'bcg_date            DATE         DEFAULT NULL,',
    'opv_0               DATE         DEFAULT NULL,',
    'opv_1               DATE         DEFAULT NULL,',
    'opv_2               DATE         DEFAULT NULL,',
    'opv_3               DATE         DEFAULT NULL,',
    'hepb_bd_within_24hr DATE         DEFAULT NULL,',
    'hepb_bd_after_24hr  DATE         DEFAULT NULL,',
    'dpt_hepb_hib_1      DATE         DEFAULT NULL,',
    'dpt_hepb_hib_2      DATE         DEFAULT NULL,',
    'dpt_hepb_hib_3      DATE         DEFAULT NULL,',
    'pcv_1               DATE         DEFAULT NULL,',
    'pcv_2               DATE         DEFAULT NULL,',
    'pcv_3               DATE         DEFAULT NULL,',
    'rota_1              DATE         DEFAULT NULL,',
    'rota_2              DATE         DEFAULT NULL,',
    'ipv                 DATE         DEFAULT NULL,',
    'measles_1           DATE         DEFAULT NULL,',
    'measles_2           DATE         DEFAULT NULL,',
    'fully_immunized            VARCHAR(10)  DEFAULT NULL,',
    'fully_immunized_date       DATE         DEFAULT NULL,',
    'td_doses_last_pregnancy    INT(11)      DEFAULT NULL,',
    'td_doses_total             INT(11)      DEFAULT NULL,',
    'pab                        VARCHAR(10)  DEFAULT NULL,',
    'nutritional_screening_date DATE         DEFAULT NULL,',
    'cinus_linked               VARCHAR(10)  DEFAULT NULL,',
    'dev_milestone              VARCHAR(10)  DEFAULT NULL,',
    'remarks                    VARCHAR(255) DEFAULT NULL,',
    'date_created        DATETIME     NOT NULL,',
    'date_last_modified  DATETIME,',
    'voided              INT(11),',
    'INDEX(visit_date),',
    'INDEX(dob))');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Adds fully_immunized_date to a register table created before it existed.
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = etl_db AND table_name = 'etl_immunization_register'
                   AND column_name = 'fully_immunized_date') THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_immunization_register ',
                    'ADD COLUMN fully_immunized_date DATE DEFAULT NULL AFTER fully_immunized');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- 4. etl_anc_register (full current shape) ---------------------------
  --    Row-per-(mother, ANC contact). A contact is one encounter carrying a
  --    contact-number obs (1-8). Per-mother fields (lnmp, edd, the
  --    HIV/counseling block) are denormalized onto every contact row so the
  --    report renderer can merge them vertically per mother.
  --    Column 28 of the paper register (partner_target_pop) has no source
  --    field on the ANC forms and is always NULL (declared so the report SQL
  --    can reference it).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_anc_register (',
    'patient_id           INT(11)      NOT NULL,',
    'contact_number       INT(11)      NOT NULL,',
    'encounter_id         INT(11),',
    'uuid                 CHAR(38),',
    -- per-mother demography (from patient tables, repeated on each contact row)
    'mother_name          VARCHAR(255) DEFAULT NULL,',
    'mrn                  VARCHAR(50)  DEFAULT NULL,',
    'age                  INT(11)      DEFAULT NULL,',
    'kebele               VARCHAR(255) DEFAULT NULL,',
    'woreda               VARCHAR(255) DEFAULT NULL,',
    -- per-mother (repeated on each contact row)
    'lnmp                 DATE         DEFAULT NULL,',
    'edd                  DATE         DEFAULT NULL,',
    -- per-contact
    'contact_date         DATE         DEFAULT NULL,',
    'ga_weeks             INT(11)      DEFAULT NULL,',
    'ultrasound_within_24w VARCHAR(10) DEFAULT NULL,',
    'syphilis_result      VARCHAR(20)  DEFAULT NULL,',
    'syphilis_treated     VARCHAR(10)  DEFAULT NULL,',
    'hepb_result          VARCHAR(20)  DEFAULT NULL,',
    'hepb_treatment       VARCHAR(10)  DEFAULT NULL,',
    'hepb_prophylaxis     VARCHAR(10)  DEFAULT NULL,',
    'td_dose              VARCHAR(20)  DEFAULT NULL,',
    'ifa_tabs             VARCHAR(10)  DEFAULT NULL,',
    'deworming            VARCHAR(10)  DEFAULT NULL,',
    'muac                 DECIMAL(5,1) DEFAULT NULL,',
    -- per-mother HIV / counseling block (page-2 Initial Evaluation)
    'hiv_accepted         VARCHAR(10)  DEFAULT NULL,',
    'hiv_result           VARCHAR(20)  DEFAULT NULL,',
    'target_pop_cat       VARCHAR(50)  DEFAULT NULL,',
    'hiv_posttest_counsel VARCHAR(10)  DEFAULT NULL,',
    'linked_pmtct         VARCHAR(10)  DEFAULT NULL,',
    'known_pos_from_art   VARCHAR(10)  DEFAULT NULL,',
    'partner_hiv_accepted VARCHAR(10)  DEFAULT NULL,',
    'partner_hiv_result   VARCHAR(20)  DEFAULT NULL,',
    'partner_target_pop   VARCHAR(50)  DEFAULT NULL,',  -- col 28: always NULL (no source)
    'partner_linked_art   VARCHAR(10)  DEFAULT NULL,',
    'counsel_danger       VARCHAR(10)  DEFAULT NULL,',
    'counsel_nutrition    VARCHAR(10)  DEFAULT NULL,',
    'counsel_ecd          VARCHAR(10)  DEFAULT NULL,',
    'counsel_infant_feed  VARCHAR(10)  DEFAULT NULL,',
    'counsel_fp           VARCHAR(10)  DEFAULT NULL,',
    'remarks              VARCHAR(255) DEFAULT NULL,',
    'date_created         DATETIME     NOT NULL,',
    'date_last_modified   DATETIME,',
    'voided               INT(11),',
    'PRIMARY KEY (patient_id, contact_number),',
    'INDEX(contact_date))');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 5. etl_abortion_care_register (full current shape) -----------------
  --    One row per "Safe Abortion" form encounter (uuid
  --    1e55759a-04ca-4c6f-9d26-d7fbf1497e34); see
  --    sp_populate_etl_abortion_care_register for the field of each column.
  --    evac_ec (E&C) has no field on the form and is always NULL.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_abortion_care_register (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    -- demography
    'mrn                   VARCHAR(50)  DEFAULT NULL,',
    'age                   INT(11)      DEFAULT NULL,',
    -- pregnancy history
    'gestational_age       INT(11)      DEFAULT NULL,',
    'gravida               INT(11)      DEFAULT NULL,',
    'para                  INT(11)      DEFAULT NULL,',
    'prev_abortions        INT(11)      DEFAULT NULL,',
    -- service given
    'safe_abortion_care    VARCHAR(10)  DEFAULT NULL,',
    'post_abortion_care    VARCHAR(10)  DEFAULT NULL,',
    'diagnosis_reason      VARCHAR(1000) DEFAULT NULL,',
    -- type of uterine evacuation (single coded obs; one tick column each)
    'evac_mva              VARCHAR(10)  DEFAULT NULL,',
    'evac_ec               VARCHAR(10)  DEFAULT NULL,',   -- always NULL (no source)
    'evac_ma               VARCHAR(10)  DEFAULT NULL,',
    'evac_de               VARCHAR(10)  DEFAULT NULL,',
    'evac_other            VARCHAR(255) DEFAULT NULL,',
    -- managed as (single coded obs; one tick column each)
    'managed_outpatient    VARCHAR(10)  DEFAULT NULL,',
    'managed_inpatient     VARCHAR(10)  DEFAULT NULL,',
    'referred              VARCHAR(10)  DEFAULT NULL,',
    'drugs_dose            VARCHAR(1000) DEFAULT NULL,',
    -- post abortion contraception
    'counseled             VARCHAR(10)  DEFAULT NULL,',
    'expressed_desire      VARCHAR(10)  DEFAULT NULL,',
    'new_acceptor          VARCHAR(10)  DEFAULT NULL,',
    'repeat_acceptor       VARCHAR(10)  DEFAULT NULL,',
    'contraceptive_method  VARCHAR(1000) DEFAULT NULL,',
    -- HIV assessment
    'hiv_test_accepted     VARCHAR(10)  DEFAULT NULL,',
    'target_population     VARCHAR(255) DEFAULT NULL,',
    'hiv_test_result       VARCHAR(20)  DEFAULT NULL,',
    'hiv_posttest_counsel  VARCHAR(10)  DEFAULT NULL,',
    'hiv_linked_art        VARCHAR(10)  DEFAULT NULL,',
    -- outcome
    'complications         VARCHAR(1000) DEFAULT NULL,',
    'death                 VARCHAR(10)  DEFAULT NULL,',
    'other_treatment       VARCHAR(10)  DEFAULT NULL,',
    'other_service_code    VARCHAR(255) DEFAULT NULL,',
    'remarks               VARCHAR(255) DEFAULT NULL,',
    'provider_name         VARCHAR(255) DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Widens the joined text columns of an abortion care register created with
  -- VARCHAR(255) ones.
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = etl_db AND table_name = 'etl_abortion_care_register'
               AND column_name = 'diagnosis_reason' AND character_maximum_length < 1000) THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_abortion_care_register ',
                    'MODIFY diagnosis_reason VARCHAR(1000) DEFAULT NULL, ',
                    'MODIFY drugs_dose VARCHAR(1000) DEFAULT NULL, ',
                    'MODIFY contraceptive_method VARCHAR(1000) DEFAULT NULL, ',
                    'MODIFY complications VARCHAR(1000) DEFAULT NULL');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- 6. etl_delivery_register (full current shape) ----------------------
  --    Row-per-delivery-encounter (one Delivery Summary visit = one row).
  --    Source form: "Delivery Summary" (uuid
  --    1d1c5df2-de55-11eb-ba80-0242ac130004).
  --    Several paper "Mode of delivery" / "Maternal status" / "Obstetric
  --    complication" / "Newborn outcome" / "Vaccinated at birth" columns map to
  --    a SINGLE coded obs whose answer drives a row of tick columns.
  --    Paper columns that have no clean source field on the current Delivery
  --    Summary form are intentionally always NULL (declared so the report SQL
  --    can reference them): partograph_used (7), episiotomy (11), other_mode (12),
  --    maternal_stable (15), maternal_unstable_ref (16), maternal_died (17),
  --    maternal_death_cause (18), preeclampsia (19), live_birth_died (30),
  --    newborn_mrn (31), chlorhexidine (34), hiv_retesting (37),
  --    known_hiv_pos (39), target_pop (40), linked_pmtct (41),
  --    partner_hiv_accepted (45), partner_hiv_result (46), partner_linked_art (47),
  --    partner_target_pop (48), new_acceptor (49), repeat_acceptor (50),
  --    ippfp_method (51), nb_prematurity (52), nb_sepsis (53), nb_resp_distress (54),
  --    nb_low_birth_weight (55), nb_congenital (56), nb_other_problem (57),
  --    breastfeeding_time (58), oxygen_resuscitated (59), resuscitated_survived (60),
  --    newborn_died (61), age_at_death (62), newborn_death_cause (63),
  --    birth_notification (64).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_delivery_register (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    -- identification
    'mrn                   VARCHAR(50)  DEFAULT NULL,',          -- (2)
    'mother_name           VARCHAR(255) DEFAULT NULL,',          -- (3)
    'age                   INT(11)      DEFAULT NULL,',          -- (4)
    'kebele                VARCHAR(255) DEFAULT NULL,',          -- (5)
    -- labor & mode of delivery
    'delivery_datetime     DATETIME     DEFAULT NULL,',          -- (6)
    'partograph_used       VARCHAR(10)  DEFAULT NULL,',          -- (7)  always NULL
    'svd                   VARCHAR(10)  DEFAULT NULL,',          -- (8)
    'caesarean             VARCHAR(10)  DEFAULT NULL,',          -- (9)
    'forceps_vacuum        VARCHAR(10)  DEFAULT NULL,',          -- (10)
    'episiotomy            VARCHAR(10)  DEFAULT NULL,',          -- (11) always NULL
    'other_mode            VARCHAR(10)  DEFAULT NULL,',          -- (12) assisted breech
    -- active management of 3rd stage labour
    'uterotonic_code       VARCHAR(20)  DEFAULT NULL,',          -- (13)
    'uterotonic_other      VARCHAR(10)  DEFAULT NULL,',          -- other uterotonic given
    'cct                   VARCHAR(10)  DEFAULT NULL,',          -- (14)
    -- maternal status
    'maternal_stable       VARCHAR(10)  DEFAULT NULL,',          -- (15) always NULL
    'maternal_unstable_ref VARCHAR(10)  DEFAULT NULL,',          -- (16) always NULL
    'maternal_died         VARCHAR(10)  DEFAULT NULL,',          -- (17) always NULL
    'maternal_death_cause  VARCHAR(20)  DEFAULT NULL,',          -- (18) always NULL
    -- obstetric complications
    'preeclampsia          VARCHAR(10)  DEFAULT NULL,',          -- (19) always NULL
    'eclampsia             VARCHAR(10)  DEFAULT NULL,',          -- (20)
    'aph                   VARCHAR(10)  DEFAULT NULL,',          -- (21)
    'pph                   VARCHAR(10)  DEFAULT NULL,',          -- (22)
    'other_obstetric       VARCHAR(10)  DEFAULT NULL,',          -- (23)
    'referred              VARCHAR(10)  DEFAULT NULL,',          -- (24)
    -- newborn birth outcome
    'alive                 VARCHAR(10)  DEFAULT NULL,',          -- (25)
    'apgar_1_5             VARCHAR(20)  DEFAULT NULL,',          -- (26)
    'sex                   VARCHAR(10)  DEFAULT NULL,',          -- (27)
    'weight_grams          INT(11)      DEFAULT NULL,',          -- (28)
    'still_birth           VARCHAR(20)  DEFAULT NULL,',          -- (29)
    'live_birth_count      INT(11)      DEFAULT NULL,',          -- babies born alive; NULL when no outcome recorded
    'still_birth_count     INT(11)      DEFAULT NULL,',          -- babies still born, fresh or macerated; NULL when no outcome recorded
    'live_birth_died       VARCHAR(10)  DEFAULT NULL,',          -- (30) always NULL
    -- preventive: newborn
    'newborn_mrn           VARCHAR(50)  DEFAULT NULL,',          -- (31) always NULL
    'vitamin_k             VARCHAR(10)  DEFAULT NULL,',          -- (32)
    'ttc_eye               VARCHAR(10)  DEFAULT NULL,',          -- (33)
    'chlorhexidine         VARCHAR(10)  DEFAULT NULL,',          -- (34) always NULL
    'vaccinated_at_birth   VARCHAR(20)  DEFAULT NULL,',          -- (35)
    -- preventive: maternal HIV
    'hiv_accepted          VARCHAR(10)  DEFAULT NULL,',          -- (36)
    'hiv_retesting         VARCHAR(10)  DEFAULT NULL,',          -- (37) always NULL
    'hiv_result            VARCHAR(20)  DEFAULT NULL,',          -- (38)
    'known_hiv_pos         VARCHAR(10)  DEFAULT NULL,',          -- (39) always NULL
    'target_pop            VARCHAR(50)  DEFAULT NULL,',          -- (40) always NULL
    'linked_pmtct          VARCHAR(20)  DEFAULT NULL,',          -- (41) always NULL
    'feeding_counseled     VARCHAR(20)  DEFAULT NULL,',          -- (42)
    'mother_art_regimen    VARCHAR(255) DEFAULT NULL,',          -- (43)
    'newborn_arv           VARCHAR(255) DEFAULT NULL,',          -- (44)
    -- partner HIV testing
    'partner_hiv_accepted  VARCHAR(10)  DEFAULT NULL,',          -- (45) always NULL
    'partner_hiv_result    VARCHAR(20)  DEFAULT NULL,',          -- (46) always NULL
    'partner_linked_art    VARCHAR(10)  DEFAULT NULL,',          -- (47) always NULL
    'partner_target_pop    VARCHAR(50)  DEFAULT NULL,',          -- (48) always NULL
    -- IPPFP
    'new_acceptor          VARCHAR(10)  DEFAULT NULL,',          -- (49) always NULL
    'repeat_acceptor       VARCHAR(10)  DEFAULT NULL,',          -- (50) always NULL
    'ippfp_method          VARCHAR(50)  DEFAULT NULL,',          -- (51) always NULL
    -- newborn problems
    'nb_prematurity        VARCHAR(10)  DEFAULT NULL,',          -- (52) always NULL
    'nb_sepsis             VARCHAR(10)  DEFAULT NULL,',          -- (53) always NULL
    'nb_resp_distress      VARCHAR(10)  DEFAULT NULL,',          -- (54) always NULL
    'nb_low_birth_weight   VARCHAR(10)  DEFAULT NULL,',          -- (55) always NULL
    'nb_congenital         VARCHAR(10)  DEFAULT NULL,',          -- (56) always NULL
    'nb_other_problem      VARCHAR(255) DEFAULT NULL,',          -- (57) always NULL
    'breastfeeding_time    VARCHAR(20)  DEFAULT NULL,',          -- (58) always NULL
    -- newborn treatment & outcome
    'oxygen_resuscitated   VARCHAR(10)  DEFAULT NULL,',          -- (59) always NULL
    'resuscitated_survived VARCHAR(10)  DEFAULT NULL,',          -- (60) always NULL
    'newborn_died          VARCHAR(10)  DEFAULT NULL,',          -- (61) always NULL
    'age_at_death          VARCHAR(50)  DEFAULT NULL,',          -- (62) always NULL
    'newborn_death_cause   VARCHAR(20)  DEFAULT NULL,',          -- (63) always NULL
    'birth_notification    VARCHAR(10)  DEFAULT NULL,',          -- (64) always NULL
    'managed_by            VARCHAR(255) DEFAULT NULL,',          -- (65)
    'remark                VARCHAR(255) DEFAULT NULL,',          -- (66)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(delivery_datetime),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Adds uterotonic_other to a delivery register created before it existed.
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = etl_db AND table_name = 'etl_delivery_register'
                   AND column_name = 'uterotonic_other') THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_delivery_register ',
                    'ADD COLUMN uterotonic_other VARCHAR(10) DEFAULT NULL AFTER uterotonic_code');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- Adds the birth counts to a delivery register created before they existed,
  -- and clears its sync-log row so the next sync rebuilds every row with them.
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = etl_db AND table_name = 'etl_delivery_register'
                   AND column_name = 'live_birth_count') THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_delivery_register ',
                    'ADD COLUMN live_birth_count INT(11) DEFAULT NULL AFTER still_birth, ',
                    'ADD COLUMN still_birth_count INT(11) DEFAULT NULL AFTER live_birth_count');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
    SET @s = CONCAT('DELETE FROM `', etl_db, '`.etl_sync_log WHERE table_name = ''etl_delivery_register''');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- 7. etl_family_planning_register (full current shape) ---------------
  --    Row-per-FP-visit-encounter (one Family Planning Register visit =
  --    one encounter = one row). Source form: "Family Planning Register"
  --    (uuid 70577a57-5ec5-48b5-b15c-8d580fd6181d).
  --    Identification columns (mrn, client_name, age, sex) come from the
  --    patient/demographics. New/Repeat acceptor derive from the single
  --    coded "User Type" obs (New -> col 7 tick, Existing -> col 8 tick).
  --    Every paper column has a source field on the current form, so none
  --    are intentionally NULL here.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_family_planning_register (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    -- identification
    'mrn                   VARCHAR(50)  DEFAULT NULL,',          -- (2)
    'client_name           VARCHAR(255) DEFAULT NULL,',          -- (3)
    'age                   INT(11)      DEFAULT NULL,',          -- (4)
    'sex                   VARCHAR(10)  DEFAULT NULL,',          -- (5)
    -- registration
    'reg_date              DATE         DEFAULT NULL,',          -- (6)
    'new_acceptor          VARCHAR(10)  DEFAULT NULL,',          -- (7)
    'repeat_acceptor       VARCHAR(10)  DEFAULT NULL,',          -- (8)
    -- HIV testing & counseling
    'hiv_test_offered      VARCHAR(10)  DEFAULT NULL,',          -- (9)
    'hiv_test_performed    VARCHAR(10)  DEFAULT NULL,',          -- (10)
    'hiv_result            VARCHAR(10)  DEFAULT NULL,',          -- (11)
    'hiv_counsel_offered   VARCHAR(10)  DEFAULT NULL,',          -- (12)
    'hiv_pos_linked_art    VARCHAR(10)  DEFAULT NULL,',          -- (13)
    'target_pop_cat        VARCHAR(10)  DEFAULT NULL,',          -- (14)
    -- visit / clinical
    'td_status_checked     VARCHAR(10)  DEFAULT NULL,',          -- (15)
    'contraindication_iucd VARCHAR(10)  DEFAULT NULL,',          -- (16)
    'visit_number          INT(11)      DEFAULT NULL,',          -- (17)
    'visit_date            DATE         DEFAULT NULL,',          -- (18)
    'contraceptive_code    VARCHAR(20)  DEFAULT NULL,',          -- (19)
    'appointment_date      DATE         DEFAULT NULL,',          -- (20)
    'remark                VARCHAR(500) DEFAULT NULL,',          -- (21)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 8. etl_lafp_removal_register (full current shape) ------------------
  --    Row-per-LAFP-removal-encounter (one Long Acting Family Planning
  --    Removal Register visit = one encounter = one row). Source form:
  --    "Long Acting Family Planning Removal Register"
  --    (uuid fa6b8584-5128-4871-8146-c819fd7188b2).
  --    Identification columns (mrn, client_name, age) come from the obs/
  --    patient demographics. duration_months (paper col 10) is taken from
  --    whichever per-method numeric duration field is filled on the form.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_lafp_removal_register (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    -- identification
    'mrn                   VARCHAR(50)  DEFAULT NULL,',          -- (2)
    'client_name           VARCHAR(255) DEFAULT NULL,',          -- (3)
    'age                   INT(11)      DEFAULT NULL,',          -- (4)
    -- registration / LAFP
    'reg_date              DATE         DEFAULT NULL,',          -- (5)
    'insertion_date        DATE         DEFAULT NULL,',          -- (6)
    'lafp_type             VARCHAR(20)  DEFAULT NULL,',          -- (7)
    'lafp_place            VARCHAR(20)  DEFAULT NULL,',          -- (8)
    -- removal
    'removal_date          DATE         DEFAULT NULL,',          -- (9)
    'duration_months       INT(11)      DEFAULT NULL,',          -- (10) per-method numeric obs
    'removal_reason        VARCHAR(10)  DEFAULT NULL,',          -- (11)
    -- HIV testing & counseling
    'hiv_test_offered      VARCHAR(10)  DEFAULT NULL,',          -- (12)
    'hiv_test_performed    VARCHAR(10)  DEFAULT NULL,',          -- (13)
    'hiv_result            VARCHAR(10)  DEFAULT NULL,',          -- (14)
    'hiv_counsel_offered   VARCHAR(10)  DEFAULT NULL,',          -- (15)
    'hiv_pos_linked_art    VARCHAR(10)  DEFAULT NULL,',          -- (16)
    'target_pop_cat        VARCHAR(10)  DEFAULT NULL,',          -- (17)
    'post_removal_contra   VARCHAR(10)  DEFAULT NULL,',          -- (18)
    'remark                VARCHAR(500) DEFAULT NULL,',          -- (19)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(removal_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 9. etl_td_register (full current shape) ----------------------------
  --    Row-per-woman Tetanus Diphtheria register. Source form: "TTI
  --    Immunization" (uuid 097fbc8c-4443-4cb4-aa41-82d81c8467d0), which
  --    records TT1..TT5 as obs groups each holding a shared "Date Given"
  --    concept; the pivot distinguishes doses by the parent group concept.
  --    The paper form splits the Td series into Pregnant vs Non-pregnant
  --    columns but the form has no pregnancy split, so per the gap analysis
  --    the TT1..TT5 dates feed the PREGNANT columns and the non-pregnant
  --    columns (plus address, reg date and remarks) stay NULL in the report
  --    SQL. visit_date is the first TTI encounter date (registration proxy,
  --    used for the report date range).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_td_register (',
    'patient_id            INT(11)      NOT NULL PRIMARY KEY,',
    'first_encounter_id    INT(11),',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'mrn                   VARCHAR(50)  DEFAULT NULL,',          -- (2)
    'client_name           VARCHAR(255) DEFAULT NULL,',          -- (3)
    'dob                   DATE         DEFAULT NULL,',          -- (4) age derived
    'td1_pregnant          DATE         DEFAULT NULL,',          -- (9)
    'td2_pregnant          DATE         DEFAULT NULL,',          -- (10)
    'td3_pregnant          DATE         DEFAULT NULL,',          -- (11)
    'td4_pregnant          DATE         DEFAULT NULL,',          -- (12)
    'td5_pregnant          DATE         DEFAULT NULL,',          -- (13)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 10. etl_adolescent_nutrition_register (full current shape) ----------
  --    Row-per-adolescent Adolescent Nutrition Register. Source form:
  --    "Nutrition" (uuid d2e964c9-c546-4444-8fca-5179a22c8b31). The paper
  --    register has 47 columns but this form captures almost none of them;
  --    per the report gap analysis (section 7) only the Nutritional Status
  --    (mapped to the paper col 9 classification code) and the Remark are
  --    modeled here, plus patient-level identification (mrn/name/dob/sex).
  --    Deworming doses, the per-month nutritional screening grid (cols
  --    10-21), and the weekly IFA grid (cols 23-46) have no source field and
  --    stay NULL in the report SQL (not declared here). The register is
  --    per-PATIENT: the latest Nutritional Status / Remark obs across the
  --    patient's Nutrition encounters win. visit_date is the first Nutrition
  --    encounter date (registration proxy, used for the report date range).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_adolescent_nutrition_register (',
    'patient_id            INT(11)      NOT NULL PRIMARY KEY,',
    'first_encounter_id    INT(11),',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'mrn                   VARCHAR(50)  DEFAULT NULL,',          -- (2)
    'client_name           VARCHAR(255) DEFAULT NULL,',          -- (3)
    'dob                   DATE         DEFAULT NULL,',          -- (6) age derived
    'sex                   VARCHAR(1)   DEFAULT NULL,',          -- (6) M/F
    'nutritional_status    VARCHAR(10)  DEFAULT NULL,',          -- (9) classification code
    'remark                VARCHAR(500) DEFAULT NULL,',          -- (47)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 11. etl_ayh_register (full current shape) ---------------------------
  --    Integrated Adolescent and Youth Health (AYH) Service Register.
  --    Row-per-QUALIFYING-ENCOUNTER: there is no dedicated AYH form in the
  --    content package, so the register is assembled ACROSS three source
  --    form families (report gap analysis, section 8) for clients aged
  --    10-29 at the encounter date:
  --      * "Family Planning Register"      70577a57-5ec5-48b5-b15c-8d580fd6181d
  --      * "Comprehensive Abortion Care"   68bd7f46-177c-44b3-a6fa-0ef05b32d89b
  --      * "Safe Abortion"                 1e55759a-04ca-4c6f-9d26-d7fbf1497e34
  --    Each encounter yields exactly one row dated by that encounter; the
  --    columns belonging to the OTHER form family stay NULL on that row (no
  --    cross-encounter blending, so every row is truthful to one real visit).
  --    source_form records which family the row came from ('FP' / 'CAC' /
  --    'SAC') for traceability.
  --
  --    The paper register has 30 columns. Only the ones below have a source
  --    field anywhere in the package; the remaining 15 paper columns are
  --    emitted as constant NULL by the report SQL and are NOT declared here:
  --    col 5 (Woreda/Kebele), 6 (Gott/Ketena), 9 (comprehensive AYH
  --    counseling), 10 (referred from), 12 (HIV re-testing accepted),
  --    19 (HCG pregnancy test), 22 (STI syndromic), 23 (substance abuse),
  --    24 (psychotic problem), 25 (SGBV survivor), 26 (NCD screening),
  --    27 (menstrual hygiene) and 28 (refer/link to other service).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_ayh_register (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',                                -- (8)
    'source_form           VARCHAR(10)  DEFAULT NULL,',           -- FP | CAC | SAC
    -- personal identification
    'mrn                   VARCHAR(50)  DEFAULT NULL,',           -- (2)
    'client_name           VARCHAR(255) DEFAULT NULL,',           -- (3)
    'dob                   DATE         DEFAULT NULL,',           -- (4) age derived
    'sex                   VARCHAR(1)   DEFAULT NULL,',           -- (4) M/F
    'age                   INT(11)      DEFAULT NULL,',           -- (4) age at visit
    'marital_status        VARCHAR(10)  DEFAULT NULL,',           -- (7) M/S/D/W
    -- HIV testing
    'hiv_test_accepted     VARCHAR(10)  DEFAULT NULL,',           -- (11)
    'hiv_test_status       VARCHAR(10)  DEFAULT NULL,',           -- (13) P/N
    'known_hiv_pos_art     VARCHAR(10)  DEFAULT NULL,',           -- (14)
    'target_pop_cat        VARCHAR(20)  DEFAULT NULL,',           -- (15) A..I
    -- family planning
    'new_acceptor          VARCHAR(10)  DEFAULT NULL,',           -- (16)
    'repeat_acceptor       VARCHAR(10)  DEFAULT NULL,',           -- (17)
    'contraceptive_code    VARCHAR(50)  DEFAULT NULL,',           -- (18)
    -- abortion care
    'safe_abortion_care    VARCHAR(10)  DEFAULT NULL,',           -- (20)
    'post_abortion_care    VARCHAR(10)  DEFAULT NULL,',           -- (21)
    -- footer
    'provider_name         VARCHAR(255) DEFAULT NULL,',           -- (29)
    'remark                VARCHAR(500) DEFAULT NULL,',           -- (30)
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 12. etl_gmp_register (full current shape) ---------------------------
  --    GMP and <5 years Nutrition Screening Register (paper form #16, A3).
  --
  --    ROW GRAIN: one row per CHILD (patient), NOT per encounter. The paper
  --    form is a month GRID: each child occupies one printed line and every
  --    visit lands in a positional monthly cell. The register is therefore
  --    flattened to one wide row per child.
  --
  --    SLOT ANCHOR: the Ethiopian-calendar MONTH of the visit (Hamle=1 ..
  --    Sene=12, per the printed Ham/Neh/Mesk/.../Sen header) crossed with the
  --    register YEAR band (Year 1 / Year 2). The register year band is derived
  --    from the child's first visit: visits in the same EC year as the first
  --    visit fall in Year 1, the following EC year in Year 2. Visits outside
  --    that two-year window are not slotted (a child is only followed for 24
  --    months on one register page).
  --
  --    The paper form has three repeating blocks; each is stored as a set of
  --    24 / 24 / 12 slot columns:
  --      * GMP Under-2 (paper cols 11-34): 24 slots (Year 1 + Year 2), each
  --        holding date-of-visit (day), age in months, weight and the
  --        weight-for-age code (N / MU / SU).
  --      * U5 Nutrition Screening (paper cols 36-59): 24 slots (Year 1 +
  --        Year 2), each holding date (day), age, weight, height/length, MUAC,
  --        bilateral oedema, screening classification (N / MAM / SAM),
  --        height-for-age and developmental-milestone classification.
  --      * TAAC counselling (paper cols 61-72): 12 slots (Year 1), each
  --        holding date (day), age and the four counselling ticks
  --        (breastfeeding, initiation of complementary feeding, complementary
  --        feeding code, feeding of sick child, care for child development).
  --
  --    Storing 24x4 + 24x9 + 12x7 discrete columns would be ~380 columns and
  --    exceed practical row limits, so each block's per-slot payload is held
  --    as a single compact VARCHAR per slot; the report SQL splits it into the
  --    printed sub-rows. The slot column naming is gmp_y{1,2}_m{1..12},
  --    scr_y{1,2}_m{1..12} and taac_m{1..12}.
  --
  --    Paper columns with no source field anywhere in the content package are
  --    NOT declared here and are emitted as constant NULL by the report SQL:
  --    col 7 (Woreda/Kebele), col 8 (Gott/Ketena) and col 9 (PSNP
  --    beneficiary). See the report gap analysis, section 9.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_gmp_register (',
    'patient_id            INT(11)      NOT NULL PRIMARY KEY,',
    'uuid                  CHAR(38),',
    'first_visit_date      DATE         DEFAULT NULL,',   -- anchors the Year 1 band
    'last_visit_date       DATE         DEFAULT NULL,',   -- for date-range filtering
    'register_ec_year      INT(11)      DEFAULT NULL,',   -- EC year of the first visit (Year 1)
    -- personal identification (paper cols 1-9)
    'mrn                   VARCHAR(50)  DEFAULT NULL,',   -- (2)
    'child_name            VARCHAR(255) DEFAULT NULL,',   -- (3)
    'dob                   DATE         DEFAULT NULL,',   -- (4)
    'age_months            INT(11)      DEFAULT NULL,',   -- (5) age in months at last visit
    'sex                   VARCHAR(1)   DEFAULT NULL,',   -- (5) M/F
    'mother_name           VARCHAR(255) DEFAULT NULL,',   -- (6) from EPI / Infant Immunization Card
    -- GMP Under-2 monthly slots (paper cols 11-34), Year 1 then Year 2
    'gmp_y1_m1  VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m2  VARCHAR(80) DEFAULT NULL,',
    'gmp_y1_m3  VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m4  VARCHAR(80) DEFAULT NULL,',
    'gmp_y1_m5  VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m6  VARCHAR(80) DEFAULT NULL,',
    'gmp_y1_m7  VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m8  VARCHAR(80) DEFAULT NULL,',
    'gmp_y1_m9  VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m10 VARCHAR(80) DEFAULT NULL,',
    'gmp_y1_m11 VARCHAR(80) DEFAULT NULL,', 'gmp_y1_m12 VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m1  VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m2  VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m3  VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m4  VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m5  VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m6  VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m7  VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m8  VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m9  VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m10 VARCHAR(80) DEFAULT NULL,',
    'gmp_y2_m11 VARCHAR(80) DEFAULT NULL,', 'gmp_y2_m12 VARCHAR(80) DEFAULT NULL,',
    -- U5 nutrition screening monthly slots (paper cols 36-59), Year 1 then Year 2
    'scr_y1_m1  VARCHAR(160) DEFAULT NULL,', 'scr_y1_m2  VARCHAR(160) DEFAULT NULL,',
    'scr_y1_m3  VARCHAR(160) DEFAULT NULL,', 'scr_y1_m4  VARCHAR(160) DEFAULT NULL,',
    'scr_y1_m5  VARCHAR(160) DEFAULT NULL,', 'scr_y1_m6  VARCHAR(160) DEFAULT NULL,',
    'scr_y1_m7  VARCHAR(160) DEFAULT NULL,', 'scr_y1_m8  VARCHAR(160) DEFAULT NULL,',
    'scr_y1_m9  VARCHAR(160) DEFAULT NULL,', 'scr_y1_m10 VARCHAR(160) DEFAULT NULL,',
    'scr_y1_m11 VARCHAR(160) DEFAULT NULL,', 'scr_y1_m12 VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m1  VARCHAR(160) DEFAULT NULL,', 'scr_y2_m2  VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m3  VARCHAR(160) DEFAULT NULL,', 'scr_y2_m4  VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m5  VARCHAR(160) DEFAULT NULL,', 'scr_y2_m6  VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m7  VARCHAR(160) DEFAULT NULL,', 'scr_y2_m8  VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m9  VARCHAR(160) DEFAULT NULL,', 'scr_y2_m10 VARCHAR(160) DEFAULT NULL,',
    'scr_y2_m11 VARCHAR(160) DEFAULT NULL,', 'scr_y2_m12 VARCHAR(160) DEFAULT NULL,',
    -- TAAC counselling monthly slots (paper cols 61-72), Year 1
    'taac_m1  VARCHAR(120) DEFAULT NULL,', 'taac_m2  VARCHAR(120) DEFAULT NULL,',
    'taac_m3  VARCHAR(120) DEFAULT NULL,', 'taac_m4  VARCHAR(120) DEFAULT NULL,',
    'taac_m5  VARCHAR(120) DEFAULT NULL,', 'taac_m6  VARCHAR(120) DEFAULT NULL,',
    'taac_m7  VARCHAR(120) DEFAULT NULL,', 'taac_m8  VARCHAR(120) DEFAULT NULL,',
    'taac_m9  VARCHAR(120) DEFAULT NULL,', 'taac_m10 VARCHAR(120) DEFAULT NULL,',
    'taac_m11 VARCHAR(120) DEFAULT NULL,', 'taac_m12 VARCHAR(120) DEFAULT NULL,',
    -- footer
    'action_code           VARCHAR(50)  DEFAULT NULL,',   -- (73) action taken code(s) 1-6
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(first_visit_date),',
    'INDEX(last_visit_date))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 13. etl_immunization_form (full current shape) -----------------------
  --    Flattening of the O3 patient-chart IMMUNIZATIONS widget
  --    (@openmrs/esm-patient-immunizations-app), which is NOT an AMPATH form
  --    and has no form JSON: it writes through the FHIR Immunization resource.
  --    Encounters carry the type named by global property
  --    fhir2.immunizationsEncounterTypeUuid (29c02aff-… "Immunizations").
  --
  --    This is a SEPARATE table from etl_immunization_register, which is
  --    pivoted row-per-patient into fixed paper-register columns from these
  --    widget doses and the AMPATH register forms' flat obs. The widget stores each dose as an obs GROUP under
  --    concept 1421 IMMUNIZATION HISTORY, and one encounter may hold MANY dose
  --    groups, so a row-per-encounter pivot cannot represent it without
  --    fabricating doses.
  --
  --    ROW GRAIN: one row per DOSE (one obs group). obs_group_id is the dose
  --    identity and the primary key. Group members captured:
  --      984    IMMUNIZATIONS                 coded    -> vaccine_concept_id
  --      1410   VACCINATION DATE              datetime -> vaccination_date
  --      1418   IMMUNIZATION SEQUENCE NUMBER  numeric  -> dose_number
  --      1419   VACCINE MANUFACTURER          text     -> manufacturer
  --      1420   VACCINE LOT NUMBER            text     -> lot_number
  --      165907 Vaccine lot expiration date   datetime -> lot_expiration_date
  --      161011 Free text comment             text     -> note
  --    The widget's "Next dose date" input is NOT modeled: no concept for it
  --    exists in the dictionary and it never appears as a group member, i.e.
  --    the field is never persisted to obs. It is deliberately not declared
  --    rather than carried as a permanently-NULL column.
  --
  --    This table is not backing a paper register; it is a faithful flattening
  --    of the form, so vaccine_concept_id is kept alongside the resolved
  --    vaccine_name and no vaccine allow-list is applied (the widget records
  --    HPV, Yellow Fever, Malaria, TT and others beyond the routine schedule).
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_immunization_form (',
    'obs_group_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'encounter_id          INT(11),',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    -- dose detail
    'vaccine_concept_id    INT(11)      DEFAULT NULL,',
    'vaccine_uuid          CHAR(38)     DEFAULT NULL,',
    'vaccine_name          VARCHAR(255) DEFAULT NULL,',
    'vaccination_date      DATE         DEFAULT NULL,',
    'dose_number           INT(11)      DEFAULT NULL,',
    'manufacturer          VARCHAR(255) DEFAULT NULL,',
    'lot_number            VARCHAR(255) DEFAULT NULL,',
    'lot_expiration_date   DATE         DEFAULT NULL,',
    'note                  VARCHAR(255) DEFAULT NULL,',
    -- denormalized demographics (same shape as the other registers)
    'mrn                   VARCHAR(50)  DEFAULT NULL,',
    'patient_name          VARCHAR(255) DEFAULT NULL,',
    'dob                   DATE         DEFAULT NULL,',
    'sex                   VARCHAR(10)  DEFAULT NULL,',
    'mother_name           VARCHAR(255) DEFAULT NULL,',
    'mother_mrn            VARCHAR(50)  DEFAULT NULL,',
    'woreda                VARCHAR(255) DEFAULT NULL,',
    'kebele                VARCHAR(255) DEFAULT NULL,',
    'house_no              VARCHAR(100) DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(vaccination_date),',
    'INDEX(vaccine_uuid),',
    'INDEX(patient_id),',
    'INDEX(encounter_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Adds vaccine_uuid to a form table created before it existed and fills it
  -- for the rows already loaded.
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = etl_db AND table_name = 'etl_immunization_form'
                   AND column_name = 'vaccine_uuid') THEN
    SET @s = CONCAT('ALTER TABLE `', etl_db, '`.etl_immunization_form ',
                    'ADD COLUMN vaccine_uuid CHAR(38) DEFAULT NULL AFTER vaccine_concept_id, ',
                    'ADD INDEX (vaccine_uuid)');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
    SET @s = CONCAT('UPDATE `', etl_db, '`.etl_immunization_form f ',
                    'INNER JOIN concept c ON c.concept_id = f.vaccine_concept_id ',
                    'SET f.vaccine_uuid = c.uuid');
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;

  -- 14. etl_central_triage (full current shape) --------------------------
  --    One row per non-voided "Central Triage Form" encounter (form uuid
  --    ff723d59-0650-4b84-858d-c1045b690683) of a non-voided patient: the
  --    encounter's latest BP, RBS and referral answers, with the patient's
  --    sex and date of birth.
  --      5085  Systolic BP          numeric -> systolic_bp
  --      5086  Diastolic BP         numeric -> diastolic_bp
  --      887   RBS (mg/dl)          numeric -> rbs
  --      c371c980 Known hypertensive Yes/No -> known_hypertensive
  --      9cc79344 Eligible for DM screening Yes/No -> dm_eligible
  --      58900112 Was the patient referred Yes/No -> was_referred
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_central_triage (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'location_id           INT(11)      DEFAULT NULL,',
    'sex                   VARCHAR(10)  DEFAULT NULL,',
    'dob                   DATE         DEFAULT NULL,',
    'systolic_bp           DOUBLE       DEFAULT NULL,',
    'diastolic_bp          DOUBLE       DEFAULT NULL,',
    'rbs                   DOUBLE       DEFAULT NULL,',
    'known_hypertensive    VARCHAR(10)  DEFAULT NULL,',
    'dm_eligible           VARCHAR(10)  DEFAULT NULL,',
    'was_referred          VARCHAR(10)  DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 15. etl_post_abortion_fp (full current shape) ------------------------
  --    One row per encounter that recorded a family planning method after
  --    an abortion: a "Safe Abortion" form encounter with an accepted or
  --    post-abortion contraceptive method, or a "Family Planning" form
  --    encounter with a method and its Type of abortion, Type of evacuation
  --    or Post abortion contraception filled. method_codes lists the method
  --    categories given, comma-separated: OC, INJ, IMP, IUCD, TL, VAS, OTH.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_post_abortion_fp (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'source_form           VARCHAR(30)  DEFAULT NULL,',
    'method_codes          VARCHAR(100) DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 16. etl_pnc_followup (full current shape) ----------------------------
  --    One row per "Post Natal Follow Up Sheet" encounter. visit_period is
  --    0-24H, 24H, 25-48H, 49-72H, 73H-7D or 8-42D; place_of_delivery is SF,
  --    OF or HOME; pph is 1 when the maternal complications include PPH.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_pnc_followup (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'visit_period          VARCHAR(10)  DEFAULT NULL,',
    'place_of_delivery     VARCHAR(10)  DEFAULT NULL,',
    'pph                   TINYINT(1)   NOT NULL DEFAULT 0,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 17. etl_death_note (full current shape) ------------------------------
  --    One row per "Death Note" encounter, so a patient with more than one
  --    note has more than one row. death_date_source is DEATH, PRONOUNCED or
  --    ENCOUNTER; place_of_death is ED, ICU, WARD, OR, HOME, ARRIVAL or
  --    OTHER; pregnancy_related is YES or NO; pregnancy_timing is PREGNANT,
  --    42D or 1Y.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_death_note (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'death_date            DATE,',
    'death_date_source     VARCHAR(10)  DEFAULT NULL,',
    'place_of_death       VARCHAR(10)  DEFAULT NULL,',
    'pregnancy_related     VARCHAR(10)  DEFAULT NULL,',
    'pregnancy_timing      VARCHAR(10)  DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(death_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 18. etl_post_delivery_fp (full current shape) ------------------------
  --    One row per "Post Delivery Family Planning Checklist" encounter. age
  --    is the age in years on the visit date; method_code is the method the
  --    patient went home with: OC, INJ, IMP, IUCD, TL, CON or NONE.
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_post_delivery_fp (',
    'encounter_id          INT(11)      NOT NULL PRIMARY KEY,',
    'patient_id            INT(11)      NOT NULL,',
    'uuid                  CHAR(38),',
    'visit_date            DATE,',
    'age                   INT(11)      DEFAULT NULL,',
    'method_code           VARCHAR(10)  DEFAULT NULL,',
    'date_created          DATETIME     NOT NULL,',
    'date_last_modified    DATETIME,',
    'voided                INT(11),',
    'INDEX(visit_date),',
    'INDEX(patient_id))',
    ' DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET FOREIGN_KEY_CHECKS = 1;
END
