CREATE PROCEDURE sp_populate_all_etl()
BEGIN
  -- Reads last_sync from the per-tenant ETL schema CONCAT(DATABASE(), '_etl')
  -- and drives the incremental populate procedures. The sync_log read is
  -- dynamic because the schema name is tenant-specific.
  DECLARE v_last_sync DATETIME;
  DECLARE etl_db VARCHAR(64);
  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');

  SET @v_last_sync = NULL;
  SET @s = CONCAT('SELECT MIN(last_sync) INTO @v_last_sync FROM `', etl_db,
                  '`.etl_sync_log WHERE sync_status = ''success''');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  SET v_last_sync = @v_last_sync;

  SELECT CONCAT("ETL sync starting, last_sync=", IFNULL(v_last_sync, 'FULL LOAD')), CONCAT("Time: ", NOW());

  CALL sp_populate_etl_immunization_register(v_last_sync);
  CALL sp_populate_etl_anc_register(v_last_sync);
  CALL sp_populate_etl_abortion_care_register(v_last_sync);
  CALL sp_populate_etl_delivery_register(v_last_sync);
  CALL sp_populate_etl_family_planning_register(v_last_sync);
  CALL sp_populate_etl_lafp_removal_register(v_last_sync);
  CALL sp_populate_etl_td_register(v_last_sync);
  CALL sp_populate_etl_adolescent_nutrition_register(v_last_sync);
  CALL sp_populate_etl_ayh_register(v_last_sync);
  CALL sp_populate_etl_gmp_register(v_last_sync);
  CALL sp_populate_etl_immunization_form(v_last_sync);

  SELECT "ETL sync complete", CONCAT("Time: ", NOW());
END
