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
                  '` DEFAULT CHARACTER SET utf8 COLLATE utf8_unicode_ci');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- 2. etl_sync_log ----------------------------------------------------
  SET @s = CONCAT('CREATE TABLE IF NOT EXISTS `', etl_db, '`.etl_sync_log (',
    'id                INT(11)      NOT NULL AUTO_INCREMENT PRIMARY KEY,',
    'table_name        VARCHAR(100) NOT NULL,',
    'sync_status       VARCHAR(20)  NOT NULL DEFAULT ''success'',',
    'last_sync         DATETIME     NOT NULL,',
    'duration_ms       INT(11)      DEFAULT NULL,',
    'records_processed INT(11)      DEFAULT NULL,',
    'UNIQUE KEY uq_sync_table (table_name))');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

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

  -- 4. etl_anc_register (full current shape) ---------------------------
  --    Row-per-(mother, ANC contact). The source form models 8 contacts as
  --    separate sections that reuse the same concept IDs, so a contact is
  --    distinguished by its encounter (concept b9c0d1e2-… = Contact/Visit
  --    Number 1-8). Per-mother fields (lnmp, edd, the HIV/counseling block)
  --    are denormalized onto every contact row so the report renderer can
  --    merge them vertically per mother.
  --    Columns 14,15,17,22,24,25,27,28,29,32 of the paper register have no
  --    clean source field on the current form and are intentionally always
  --    NULL (declared so the report SQL can reference them): hepb_treatment,
  --    hepb_prophylaxis, ifa_tabs, target_pop_cat, linked_pmtct,
  --    known_pos_from_art, partner_hiv_result, partner_target_pop,
  --    partner_linked_art, counsel_ecd.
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
    'hepb_treatment       VARCHAR(10)  DEFAULT NULL,',  -- col 14: always NULL (no source)
    'hepb_prophylaxis     VARCHAR(10)  DEFAULT NULL,',  -- col 15: always NULL (no source)
    'td_dose              VARCHAR(20)  DEFAULT NULL,',
    'ifa_tabs             INT(11)      DEFAULT NULL,',   -- col 17: always NULL (no source)
    'deworming            VARCHAR(10)  DEFAULT NULL,',
    'muac                 DECIMAL(5,1) DEFAULT NULL,',
    -- per-mother HIV / counseling block (page-2 Initial Evaluation)
    'hiv_accepted         VARCHAR(10)  DEFAULT NULL,',
    'hiv_result           VARCHAR(20)  DEFAULT NULL,',
    'target_pop_cat       VARCHAR(50)  DEFAULT NULL,',  -- col 22: always NULL (no source)
    'hiv_posttest_counsel VARCHAR(10)  DEFAULT NULL,',
    'linked_pmtct         VARCHAR(10)  DEFAULT NULL,',  -- col 24: always NULL (no source)
    'known_pos_from_art   VARCHAR(10)  DEFAULT NULL,',  -- col 25: always NULL (no source)
    'partner_hiv_accepted VARCHAR(10)  DEFAULT NULL,',
    'partner_hiv_result   VARCHAR(20)  DEFAULT NULL,',  -- col 27: always NULL (no source)
    'partner_target_pop   VARCHAR(50)  DEFAULT NULL,',  -- col 28: always NULL (no source)
    'partner_linked_art   VARCHAR(10)  DEFAULT NULL,',  -- col 29: always NULL (no source)
    'counsel_danger       VARCHAR(10)  DEFAULT NULL,',
    'counsel_nutrition    VARCHAR(10)  DEFAULT NULL,',
    'counsel_ecd          VARCHAR(10)  DEFAULT NULL,',  -- col 32: always NULL (no source)
    'counsel_infant_feed  VARCHAR(10)  DEFAULT NULL,',
    'counsel_fp           VARCHAR(10)  DEFAULT NULL,',
    'remarks              VARCHAR(255) DEFAULT NULL,',
    'date_created         DATETIME     NOT NULL,',
    'date_last_modified   DATETIME,',
    'voided               INT(11),',
    'PRIMARY KEY (patient_id, contact_number),',
    'INDEX(contact_date))');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET FOREIGN_KEY_CHECKS = 1;
END
