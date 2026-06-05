SET FOREIGN_KEY_CHECKS = 0;

CREATE DATABASE IF NOT EXISTS ethiopiaemr_etl DEFAULT CHARACTER SET utf8 COLLATE utf8_unicode_ci;

CREATE TABLE IF NOT EXISTS ethiopiaemr_etl.etl_sync_log (
  id            INT(11)     NOT NULL AUTO_INCREMENT PRIMARY KEY,
  table_name    VARCHAR(100) NOT NULL,
  sync_status   VARCHAR(20)  NOT NULL DEFAULT 'success',
  last_sync     DATETIME     NOT NULL,
  duration_ms   INT(11)      DEFAULT NULL,
  records_processed INT(11)  DEFAULT NULL,
  UNIQUE KEY uq_sync_table (table_name)
);

CREATE TABLE IF NOT EXISTS ethiopiaemr_etl.etl_immunization_register (
  patient_id          INT(11)      NOT NULL PRIMARY KEY,
  first_encounter_id  INT(11),
  uuid                CHAR(38),
  visit_date          DATE,
  infant_mrn          VARCHAR(50),
  infant_name         VARCHAR(255),
  dob                 DATE,
  sex                 VARCHAR(10),
  mother_name         VARCHAR(255),
  mother_mrn          VARCHAR(50)  DEFAULT NULL,
  woreda              VARCHAR(255) DEFAULT NULL,
  kebele              VARCHAR(255) DEFAULT NULL,
  gott                VARCHAR(100) DEFAULT NULL,
  house_no            VARCHAR(100) DEFAULT NULL,
  bcg_date            DATE         DEFAULT NULL,
  opv_0               DATE         DEFAULT NULL,
  opv_1               DATE         DEFAULT NULL,
  opv_2               DATE         DEFAULT NULL,
  opv_3               DATE         DEFAULT NULL,
  hepb_bd_within_24hr DATE         DEFAULT NULL,
  hepb_bd_after_24hr  DATE         DEFAULT NULL,
  dpt_hepb_hib_1      DATE         DEFAULT NULL,
  dpt_hepb_hib_2      DATE         DEFAULT NULL,
  dpt_hepb_hib_3      DATE         DEFAULT NULL,
  pcv_1               DATE         DEFAULT NULL,
  pcv_2               DATE         DEFAULT NULL,
  pcv_3               DATE         DEFAULT NULL,
  rota_1              DATE         DEFAULT NULL,
  rota_2              DATE         DEFAULT NULL,
  ipv                 DATE         DEFAULT NULL,
  measles_1           DATE         DEFAULT NULL,
  measles_2           DATE         DEFAULT NULL,
  fully_immunized            VARCHAR(10)  DEFAULT NULL,
  td_doses_last_pregnancy    INT(11)      DEFAULT NULL,
  td_doses_total             INT(11)      DEFAULT NULL,
  pab                        VARCHAR(10)  DEFAULT NULL,
  nutritional_screening_date DATE         DEFAULT NULL,
  cinus_linked               VARCHAR(10)  DEFAULT NULL,
  dev_milestone              VARCHAR(10)  DEFAULT NULL,
  remarks                    VARCHAR(255) DEFAULT NULL,
  date_created        DATETIME     NOT NULL,
  date_last_modified  DATETIME,
  voided              INT(11),
  INDEX(visit_date),
  INDEX(dob)
);

SET FOREIGN_KEY_CHECKS = 1;
