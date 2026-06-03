CREATE PROCEDURE sp_populate_all_etl()
BEGIN
  DECLARE v_last_sync DATETIME;
  SET SESSION sql_mode = '';

  SELECT MIN(last_sync) INTO v_last_sync
  FROM ethiopiaemr_etl.etl_sync_log
  WHERE sync_status = 'success';

  SELECT CONCAT("ETL sync starting, last_sync=", IFNULL(v_last_sync, 'FULL LOAD')), CONCAT("Time: ", NOW());

  CALL sp_populate_etl_patient_demographics(v_last_sync);
  CALL sp_populate_etl_hiv_enrollment(v_last_sync);
  CALL sp_populate_etl_hiv_followup(v_last_sync);
  CALL sp_drug_event(v_last_sync);
  CALL sp_populate_etl_program_discontinuation(v_last_sync);
  CALL sp_populate_etl_immunization_register(v_last_sync);

  SELECT "ETL sync complete", CONCAT("Time: ", NOW());
END
