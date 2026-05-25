CREATE PROCEDURE sp_recreate_all_etl()
BEGIN
  SET SESSION sql_mode = '';
  SET FOREIGN_KEY_CHECKS = 0;

  SELECT CONCAT("ETL recreate starting, dropping flat tables. Time: ", NOW());

  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_patient_demographics;
  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_hiv_enrollment;
  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_patient_hiv_followup;
  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_drug_event;
  DROP TABLE IF EXISTS ethiopiaemr_etl.etl_patient_program_discontinuation;

  CREATE TABLE ethiopiaemr_etl.etl_patient_demographics (
    patient_id          INT(11)      NOT NULL PRIMARY KEY,
    uuid                CHAR(38),
    given_name          VARCHAR(255),
    middle_name         VARCHAR(255),
    family_name         VARCHAR(255),
    Gender              VARCHAR(10),
    DOB                 DATE,
    national_id_no      VARCHAR(50),
    unique_patient_no   VARCHAR(50),
    phone_number        VARCHAR(50)  DEFAULT NULL,
    birth_place         VARCHAR(50)  DEFAULT NULL,
    citizenship         VARCHAR(50)  DEFAULT NULL,
    email_address       VARCHAR(100) DEFAULT NULL,
    occupation          VARCHAR(100) DEFAULT NULL,
    next_of_kin         VARCHAR(255) DEFAULT NULL,
    next_of_kin_phone   VARCHAR(100) DEFAULT NULL,
    next_of_kin_relationship VARCHAR(100) DEFAULT NULL,
    marital_status      VARCHAR(50)  DEFAULT NULL,
    education_level     VARCHAR(50)  DEFAULT NULL,
    dead                INT(11),
    cause_of_death      INT(11),
    death_date          DATE         DEFAULT NULL,
    voided              INT(11),
    date_created        DATETIME     NOT NULL,
    date_last_modified  DATETIME,
    INDEX(patient_id),
    INDEX(Gender),
    INDEX(unique_patient_no),
    INDEX(DOB)
  );

  CREATE TABLE ethiopiaemr_etl.etl_hiv_enrollment (
    uuid                                  CHAR(38),
    patient_id                            INT(11)  NOT NULL,
    visit_id                              INT(11)  DEFAULT NULL,
    visit_date                            DATE,
    location_id                           INT(11)  DEFAULT NULL,
    encounter_id                          INT(11)  NOT NULL PRIMARY KEY,
    encounter_provider                    INT(11),
    patient_type                          INT(11),
    date_first_enrolled_in_care           DATE,
    entry_point                           INT(11),
    transfer_in_date                      DATE,
    facility_transferred_from             VARCHAR(255),
    district_transferred_from             VARCHAR(255),
    date_started_art_at_transferring_facility DATE,
    date_confirmed_hiv_positive           DATE,
    facility_confirmed_hiv_positive       VARCHAR(255),
    previous_regimen                      VARCHAR(255),
    arv_status                            INT(11),
    ever_on_pmtct                         INT(11),
    ever_on_pep                           INT(11),
    ever_on_prep                          INT(11),
    ever_on_haart                         INT(11),
    cd4_test_result                       INT(11),
    cd4_test_date                         DATE,
    viral_load_test_result                INT(11),
    viral_load_test_date                  DATE,
    who_stage                             INT(11),
    name_of_treatment_supporter           VARCHAR(255),
    relationship_of_treatment_supporter   INT(11),
    treatment_supporter_telephone         VARCHAR(100),
    treatment_supporter_address           VARCHAR(100),
    in_school                             INT(11) DEFAULT NULL,
    orphan                                INT(11) DEFAULT NULL,
    date_of_discontinuation               DATETIME,
    discontinuation_reason                INT(11),
    date_created                          DATETIME NOT NULL,
    date_last_modified                    DATETIME,
    voided                                INT(11),
    CONSTRAINT unique_hiv_enroll_uuid UNIQUE(uuid),
    INDEX(patient_id),
    INDEX(visit_id),
    INDEX(visit_date),
    INDEX(date_started_art_at_transferring_facility),
    INDEX(arv_status),
    INDEX(entry_point),
    INDEX(transfer_in_date)
  );

  CREATE TABLE ethiopiaemr_etl.etl_patient_hiv_followup (
    uuid                          CHAR(38),
    encounter_id                  INT(11)  NOT NULL PRIMARY KEY,
    patient_id                    INT(11)  NOT NULL,
    location_id                   INT(11)  DEFAULT NULL,
    visit_date                    DATE,
    visit_id                      INT(11),
    encounter_provider            INT(11),
    date_created                  DATETIME NOT NULL,
    date_last_modified            DATETIME,
    visit_scheduled               INT(11),
    person_present                INT(11),
    weight                        DOUBLE,
    systolic_pressure             DOUBLE,
    diastolic_pressure            DOUBLE,
    height                        DOUBLE,
    temperature                   DOUBLE,
    pulse_rate                    DOUBLE,
    respiratory_rate              DOUBLE,
    oxygen_saturation             DOUBLE,
    muac                          DOUBLE,
    nutritional_status            INT(11)  DEFAULT NULL,
    population_type               INT(11)  DEFAULT NULL,
    key_population_type           INT(11)  DEFAULT NULL,
    who_stage                     INT(11),
    presenting_complaints         INT(11)  DEFAULT NULL,
    on_anti_tb_drugs              INT(11)  DEFAULT NULL,
    on_ipt                        INT(11)  DEFAULT NULL,
    ever_on_ipt                   INT(11)  DEFAULT NULL,
    screened_for_tb               VARCHAR(50),
    tb_status                     INT(11),
    pregnancy_status              INT(11),
    breastfeeding                 INT(11),
    wants_pregnancy               INT(11)  DEFAULT NULL,
    family_planning_status        INT(11),
    family_planning_method        INT(11),
    ctx_adherence                 INT(11),
    ctx_dispensed                 INT(11),
    inh_dispensed                 INT(11),
    arv_adherence                 INT(11),
    condom_provided               INT(11),
    pwp_disclosure                INT(11),
    pwp_partner_tested            INT(11),
    next_appointment_date         DATE,
    stability                     INT(11),
    differentiated_care           INT(11),
    voided                        INT(11),
    CONSTRAINT unique_hiv_followup_uuid UNIQUE(uuid),
    INDEX(visit_date),
    INDEX(patient_id),
    INDEX(pregnancy_status),
    INDEX(family_planning_method),
    INDEX(condom_provided),
    INDEX(ctx_dispensed),
    INDEX(next_appointment_date)
  );

  CREATE TABLE ethiopiaemr_etl.etl_drug_event (
    uuid                      CHAR(38)     PRIMARY KEY,
    patient_id                INT(11)      NOT NULL,
    date_started              DATE,
    visit_date                DATE,
    provider                  INT(11),
    encounter_id              INT(11)      NOT NULL,
    program                   VARCHAR(50),
    regimen                   MEDIUMTEXT,
    regimen_name              VARCHAR(100),
    regimen_line              VARCHAR(50),
    discontinued              INT(11),
    regimen_discontinued      VARCHAR(255),
    regimen_stopped           INT(11),
    date_discontinued         DATE,
    reason_discontinued       INT(11),
    reason_discontinued_other VARCHAR(100),
    date_created              DATETIME     NOT NULL,
    date_last_modified        DATETIME,
    voided                    INT(11),
    INDEX(patient_id),
    INDEX(date_started),
    INDEX(date_discontinued),
    INDEX(patient_id, date_started)
  );

  CREATE TABLE ethiopiaemr_etl.etl_patient_program_discontinuation (
    uuid                          CHAR(38),
    patient_id                    INT(11)  NOT NULL,
    visit_id                      INT(11),
    visit_date                    DATETIME,
    location_id                   INT(11)  DEFAULT NULL,
    program_uuid                  CHAR(38),
    program_name                  VARCHAR(50),
    encounter_id                  INT(11)  NOT NULL PRIMARY KEY,
    discontinuation_reason        INT(11),
    effective_discontinuation_date DATE,
    trf_out_verified              INT(11),
    trf_out_verification_date     DATE,
    date_died                     DATE,
    transfer_facility             VARCHAR(100),
    transfer_date                 DATE,
    death_reason                  INT(11),
    specific_death_cause          INT(11),
    natural_causes                VARCHAR(200) DEFAULT NULL,
    non_natural_cause             VARCHAR(200) DEFAULT NULL,
    date_created                  DATETIME NOT NULL,
    date_last_modified            DATETIME,
    CONSTRAINT unique_disc_uuid UNIQUE(uuid),
    INDEX(visit_date),
    INDEX(patient_id),
    INDEX(program_name),
    INDEX(discontinuation_reason),
    INDEX(date_died)
  );

  SET FOREIGN_KEY_CHECKS = 1;

  -- Clear the sync log so the populate runs as a FULL LOAD (last_sync = NULL).
  TRUNCATE TABLE ethiopiaemr_etl.etl_sync_log;

  SELECT CONCAT("ETL recreate: tables rebuilt, starting full populate. Time: ", NOW());

  CALL sp_populate_all_etl();

  SELECT CONCAT("ETL recreate complete. Time: ", NOW());
END
