CREATE PROCEDURE sp_recreate_all_etl()
BEGIN
  -- Full rebuild against the per-tenant ETL schema CONCAT(DATABASE(), '_etl').
  -- Drops the flat tables, recreates them via sp_init_etl (which owns the
  -- canonical table shape + column migrations), clears the sync log so the
  -- next populate is a FULL LOAD, then repopulates. All ETL-schema statements
  -- are dynamic because the schema name is tenant-specific.
  DECLARE etl_db VARCHAR(64);
  SET SESSION sql_mode = '';
  SET FOREIGN_KEY_CHECKS = 0;
  SET etl_db = CONCAT(DATABASE(), '_etl');

  SELECT CONCAT("ETL recreate starting, dropping flat tables. Time: ", NOW());

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_immunization_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_anc_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_abortion_care_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_delivery_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_family_planning_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_lafp_removal_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_td_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_adolescent_nutrition_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_ayh_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_gmp_register');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_immunization_form');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_central_triage');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_post_abortion_fp');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_pnc_followup');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_death_note');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SET @s = CONCAT('DROP TABLE IF EXISTS `', etl_db, '`.etl_post_delivery_fp');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  -- Recreate schema + tables (idempotent; creates them if dropped/missing).
  CALL sp_init_etl();

  SET FOREIGN_KEY_CHECKS = 1;

  SET @s = CONCAT('TRUNCATE TABLE `', etl_db, '`.etl_sync_log');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT CONCAT("ETL recreate: tables rebuilt, starting full populate. Time: ", NOW());

  CALL sp_populate_all_etl();

  SELECT CONCAT("ETL recreate complete. Time: ", NOW());
END
