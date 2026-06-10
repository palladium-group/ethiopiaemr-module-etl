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
-- module startup, and sp_recreate_all_etl calls it before rebuilding.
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

  -- 4. Idempotent column migrations ------------------------------------
  --    Migrates per-tenant schemas created before a column existed. Each
  --    ADD COLUMN runs only when information_schema shows it is missing,
  --    so re-running sp_init_etl is a no-op once the schema is current.
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'woreda',
       'VARCHAR(255) DEFAULT NULL AFTER mother_mrn');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'kebele',
       'VARCHAR(255) DEFAULT NULL AFTER woreda');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'gott',
       'VARCHAR(100) DEFAULT NULL AFTER kebele');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'house_no',
       'VARCHAR(100) DEFAULT NULL AFTER gott');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'hepb_bd_within_24hr',
       'DATE DEFAULT NULL AFTER opv_3');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'hepb_bd_after_24hr',
       'DATE DEFAULT NULL AFTER hepb_bd_within_24hr');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'fully_immunized',
       'VARCHAR(10) DEFAULT NULL AFTER measles_2');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'td_doses_last_pregnancy',
       'INT(11) DEFAULT NULL AFTER fully_immunized');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'td_doses_total',
       'INT(11) DEFAULT NULL AFTER td_doses_last_pregnancy');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'pab',
       'VARCHAR(10) DEFAULT NULL AFTER td_doses_total');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'nutritional_screening_date',
       'DATE DEFAULT NULL AFTER pab');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'cinus_linked',
       'VARCHAR(10) DEFAULT NULL AFTER nutritional_screening_date');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'dev_milestone',
       'VARCHAR(10) DEFAULT NULL AFTER cinus_linked');
  CALL sp_add_etl_column(etl_db, 'etl_immunization_register', 'remarks',
       'VARCHAR(255) DEFAULT NULL AFTER dev_milestone');

  SET FOREIGN_KEY_CHECKS = 1;
END
