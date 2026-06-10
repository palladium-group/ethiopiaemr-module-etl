CREATE PROCEDURE sp_add_etl_column(
  IN p_schema  VARCHAR(64),
  IN p_table   VARCHAR(64),
  IN p_column  VARCHAR(64),
  IN p_def     VARCHAR(255))
BEGIN
  -- Helper used by sp_init_etl to apply idempotent column migrations against
  -- a per-tenant ETL schema. Adds the column only when information_schema
  -- shows it is missing, so calling it repeatedly is a no-op once the column
  -- exists. The schema name is dynamic (per tenant), so the ALTER is built
  -- and run via PREPARE/EXECUTE.
  DECLARE v_exists INT DEFAULT 0;

  SELECT COUNT(*) INTO v_exists
  FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = p_schema
    AND TABLE_NAME   = p_table
    AND COLUMN_NAME  = p_column;

  IF v_exists = 0 THEN
    SET @s = CONCAT('ALTER TABLE `', p_schema, '`.`', p_table,
                    '` ADD COLUMN `', p_column, '` ', p_def);
    PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;
  END IF;
END
