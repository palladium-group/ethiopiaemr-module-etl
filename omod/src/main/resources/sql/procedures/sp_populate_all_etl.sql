CREATE PROCEDURE sp_populate_all_etl()
BEGIN
  DECLARE v_last_sync DATETIME;
  SET SESSION sql_mode = '';

  SELECT MIN(last_sync) INTO v_last_sync
  FROM ethiopiaemr_etl.etl_sync_log
  WHERE sync_status = 'success';

  SELECT CONCAT("ETL sync starting, last_sync=", IFNULL(v_last_sync, 'FULL LOAD')), CONCAT("Time: ", NOW());

  CALL sp_populate_etl_immunization_register(v_last_sync);

  SELECT "ETL sync complete", CONCAT("Time: ", NOW());
END
