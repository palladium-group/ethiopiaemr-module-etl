CREATE PROCEDURE sp_populate_all_etl()
BEGIN
  -- Reads last_sync from the per-tenant ETL schema CONCAT(DATABASE(), '_etl')
  -- and drives the incremental populate procedures. The sync_log read is
  -- dynamic because the schema name is tenant-specific.
  --
  -- WATERMARK SEMANTICS. Two rules here, both load-bearing; a change to either
  -- silently drops source edits rather than failing.
  --
  -- 1. PER-TABLE, NOT GLOBAL. Each procedure receives its own last_sync from
  --    its own etl_sync_log row. The previous MIN(last_sync) across all tables
  --    handed every procedure the same watermark, so one table's successful run
  --    advanced the window for tables that had not caught up, and a table added
  --    later (with no row yet) took the oldest table's watermark instead of
  --    doing the full load it needs.
  --
  -- 2. STAMPED FROM RUN START, NOT COMPLETION. Each procedure ends by writing
  --    last_sync = NOW(), i.e. the time it FINISHED. Anything committed in the
  --    source tables while the run was in flight then falls before the new
  --    watermark and is never re-examined -- lost permanently, since the next
  --    window starts after it. This was observed on the geda tenant: an
  --    immunization dose corrected from 3 to 2 shortly after a load kept the
  --    stale value through every later sync, zeroing the EPI_MCV2.1 aggregate.
  --    So the run's start time is captured up front and written back over each
  --    table's last_sync after it succeeds. The next run re-scans the overlap;
  --    the populate procedures are all delete-then-reinsert by primary key, so
  --    reprocessing a row is idempotent.
  --
  -- Only tables that reported success this run are rewound. A table that failed
  -- keeps its older watermark so its unprocessed window is retried, and a table
  -- whose row predates this run is left alone.
  DECLARE v_run_start DATETIME;
  DECLARE etl_db VARCHAR(64);
  SET SESSION sql_mode = '';
  SET etl_db = CONCAT(DATABASE(), '_etl');

  -- Captured BEFORE any extract reads the source tables (see rule 2).
  SET v_run_start = NOW();

  SELECT CONCAT("ETL sync starting, run_start=", v_run_start), CONCAT("Time: ", NOW());

  -- Per-table watermark lookup (rule 1). A stored FUNCTION cannot be used here
  -- because the sync_log schema is tenant-specific and so must be reached
  -- through dynamic SQL, which functions disallow; hence the repeated prepare.
  -- @w is left NULL when the table has no successful row yet, which the
  -- populate procedures treat as "full load".
  SET @lookup = CONCAT('SELECT last_sync INTO @w FROM `', etl_db, '`.etl_sync_log ',
                       'WHERE sync_status = ''success'' AND table_name = ? LIMIT 1');
  PREPARE lk FROM @lookup;

  SET @t = 'etl_immunization_register';         SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_immunization_register(@w);
  SET @t = 'etl_anc_register';                  SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_anc_register(@w);
  SET @t = 'etl_abortion_care_register';        SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_abortion_care_register(@w);
  SET @t = 'etl_delivery_register';             SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_delivery_register(@w);
  SET @t = 'etl_family_planning_register';      SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_family_planning_register(@w);
  SET @t = 'etl_lafp_removal_register';         SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_lafp_removal_register(@w);
  SET @t = 'etl_td_register';                   SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_td_register(@w);
  SET @t = 'etl_adolescent_nutrition_register'; SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_adolescent_nutrition_register(@w);
  SET @t = 'etl_ayh_register';                  SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_ayh_register(@w);
  SET @t = 'etl_gmp_register';                  SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_gmp_register(@w);
  SET @t = 'etl_immunization_form';             SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_immunization_form(@w);
  SET @t = 'etl_central_triage';                SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_central_triage(@w);
  SET @t = 'etl_post_abortion_fp';              SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_post_abortion_fp(@w);
  SET @t = 'etl_pnc_followup';                  SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_pnc_followup(@w);
  SET @t = 'etl_death_note';                    SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_death_note(@w);
  SET @t = 'etl_post_delivery_fp';              SET @w = NULL; EXECUTE lk USING @t;
  CALL sp_populate_etl_post_delivery_fp(@w);

  DEALLOCATE PREPARE lk;

  -- Rewind completion-time stamps to the run's start time (rule 2). Guarded by
  -- last_sync > run_start so only rows this run actually wrote are touched.
  SET @s = CONCAT('UPDATE `', etl_db, '`.etl_sync_log ',
                  'SET last_sync = ''', DATE_FORMAT(v_run_start, '%Y-%m-%d %H:%i:%s'), ''' ',
                  'WHERE sync_status = ''success'' ',
                  'AND last_sync > ''', DATE_FORMAT(v_run_start, '%Y-%m-%d %H:%i:%s'), '''');
  PREPARE st FROM @s; EXECUTE st; DEALLOCATE PREPARE st;

  SELECT "ETL sync complete", CONCAT("Time: ", NOW());
END
