CREATE PROCEDURE sp_etl_log_not_loaded(IN p_table VARCHAR(100), IN p_status VARCHAR(20), IN p_reason VARCHAR(500))
BEGIN
  -- Records that a populate procedure could not load p_table: deletes the
  -- table's rows, writes p_status ('skipped' when the source form is not
  -- installed, 'failed' when it is installed but its content is incomplete)
  -- and p_reason to etl_sync_log, and prints the reason.
  --
  -- sp_populate_all_etl reads only 'success' rows as watermarks, so the
  -- table's next run is a full load.
  DECLARE etl_db VARCHAR(64);
  SET etl_db = CONCAT(DATABASE(), '_etl');

  IF EXISTS (SELECT 1 FROM information_schema.tables
             WHERE table_schema = etl_db AND table_name = p_table) THEN
    SET @etl_skip_sql = CONCAT('DELETE FROM `', etl_db, '`.`', p_table, '`');
    PREPARE etl_skip_st FROM @etl_skip_sql;
    EXECUTE etl_skip_st;
    DEALLOCATE PREPARE etl_skip_st;
  END IF;

  SET @etl_skip_sql = CONCAT('INSERT INTO `', etl_db, '`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed, message) ',
    'VALUES (?, ?, NOW(), 0, 0, ?) ',
    'ON DUPLICATE KEY UPDATE sync_status = ?, last_sync = NOW(), ',
    'duration_ms = 0, records_processed = 0, message = ?');
  SET @etl_skip_table = p_table;
  SET @etl_skip_status = p_status;
  SET @etl_skip_reason = p_reason;
  PREPARE etl_skip_st FROM @etl_skip_sql;
  EXECUTE etl_skip_st USING @etl_skip_table, @etl_skip_status, @etl_skip_reason, @etl_skip_status, @etl_skip_reason;
  DEALLOCATE PREPARE etl_skip_st;

  SELECT CONCAT(p_status, ' ', p_table, ': ', p_reason) AS warning;
END
