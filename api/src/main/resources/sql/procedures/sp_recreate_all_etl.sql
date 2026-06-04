CREATE PROCEDURE sp_recreate_all_etl()
BEGIN
  SET SESSION sql_mode = '';
  SET FOREIGN_KEY_CHECKS = 0;

  SELECT CONCAT("ETL recreate starting, dropping flat tables. Time: ", NOW());

  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_immunization_register;

  CREATE TABLE ethiopiaemr_etl.etl_immunization_register (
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
    bcg_date            DATE         DEFAULT NULL,
    opv_0               DATE         DEFAULT NULL,
    opv_1               DATE         DEFAULT NULL,
    opv_2               DATE         DEFAULT NULL,
    opv_3               DATE         DEFAULT NULL,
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
    date_created        DATETIME     NOT NULL,
    date_last_modified  DATETIME,
    voided              INT(11),
    INDEX(visit_date),
    INDEX(dob)
  );

  SET FOREIGN_KEY_CHECKS = 1;

  TRUNCATE TABLE ethiopiaemr_etl.etl_sync_log;

  SELECT CONCAT("ETL recreate: tables rebuilt, starting full populate. Time: ", NOW());

  CALL sp_populate_all_etl();

  SELECT CONCAT("ETL recreate complete. Time: ", NOW());
END
