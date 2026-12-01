CREATE PROCEDURE sp_etl_log_skipped(IN p_table VARCHAR(100), IN p_reason VARCHAR(500))
BEGIN
  -- Records p_table as 'skipped' in the tenant's etl_sync_log and prints
  -- p_reason. sp_populate_all_etl reads only 'success' rows as watermarks, so
  -- the table's next run is a full load.
  SET @etl_skip_sql = CONCAT('INSERT INTO `', DATABASE(), '_etl`.etl_sync_log ',
    '(table_name, sync_status, last_sync, duration_ms, records_processed) ',
    'VALUES (?, ''skipped'', NOW(), 0, 0) ',
    'ON DUPLICATE KEY UPDATE sync_status = ''skipped'', last_sync = NOW(), ',
    'duration_ms = 0, records_processed = 0');
  SET @etl_skip_table = p_table;
  PREPARE etl_skip_st FROM @etl_skip_sql;
  EXECUTE etl_skip_st USING @etl_skip_table;
  DEALLOCATE PREPARE etl_skip_st;
  SELECT CONCAT('Skipped ', p_table, ': ', p_reason) AS warning;
END
