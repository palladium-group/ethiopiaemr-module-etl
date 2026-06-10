package org.openmrs.module.ethiopiaemretl.web.controller;

import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.hibernate.Transaction;
import org.hibernate.jdbc.Work;
import org.openmrs.api.context.Context;
import org.openmrs.api.db.hibernate.DbSessionFactory;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Controller;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestMethod;
import org.springframework.web.bind.annotation.ResponseBody;

import java.sql.CallableStatement;
import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * REST endpoint: POST /ws/rest/v1/ethiopiaemretl/sync
 * Triggers an incremental ETL sync immediately (same logic as the scheduler task).
 * GET returns the current sync status from etl_sync_log.
 */
@Controller
@RequestMapping("/rest/v1/ethiopiaemretl")
public class EtlSyncController {

    private final Log log = LogFactory.getLog(getClass());

    /**
     * Runs the given stored procedure inside an explicit Hibernate transaction and commits it.
     * The original code used doWork() without committing, so the procedure's DML
     * (writes to etl_sync_log and the ETL tables) was rolled back when the session closed.
     */
    private void callProcedure(final String procCall) {
        DbSessionFactory sf = Context.getRegisteredComponents(DbSessionFactory.class).get(0);
        Transaction tx = sf.getHibernateSessionFactory().getCurrentSession().beginTransaction();
        try {
            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    try (Statement stmt = conn.createStatement()) {
                        stmt.execute("SET SESSION sql_mode = ''");
                    }
                    try (CallableStatement cs = conn.prepareCall(procCall)) {
                        cs.execute();
                    }
                }
            });
            tx.commit();
        } catch (RuntimeException e) {
            try { tx.rollback(); } catch (Exception ignored) {}
            throw e;
        }
    }

    @RequestMapping(value = "/sync", method = RequestMethod.POST,
            produces = MediaType.APPLICATION_JSON_VALUE)
    @ResponseBody
    public Map<String, Object> triggerSync() {
        Map<String, Object> result = new LinkedHashMap<>();
        long start = System.currentTimeMillis();

        if (!Context.isAuthenticated()) {
            result.put("status", "error");
            result.put("message", "Authentication required");
            return result;
        }

        try {
            callProcedure("{call sp_populate_all_etl()}");
            result.put("status", "success");
            result.put("message", "ETL sync completed successfully");
            result.put("durationMs", System.currentTimeMillis() - start);
        } catch (Exception e) {
            log.error("ETL manual sync failed", e);
            result.put("status", "error");
            result.put("message", e.getMessage());
        }

        return result;
    }

    @RequestMapping(value = "/recreate", method = RequestMethod.POST,
            produces = MediaType.APPLICATION_JSON_VALUE)
    @ResponseBody
    public Map<String, Object> recreateTables() {
        Map<String, Object> result = new LinkedHashMap<>();
        long start = System.currentTimeMillis();

        if (!Context.isAuthenticated()) {
            result.put("status", "error");
            result.put("message", "Authentication required");
            return result;
        }

        try {
            callProcedure("{call sp_recreate_all_etl()}");
            result.put("status", "success");
            result.put("message", "ETL tables recreated and repopulated successfully");
            result.put("durationMs", System.currentTimeMillis() - start);
        } catch (Exception e) {
            log.error("ETL recreate tables failed", e);
            result.put("status", "error");
            result.put("message", e.getMessage());
        }

        return result;
    }

    @RequestMapping(value = "/sync/status", method = RequestMethod.GET,
            produces = MediaType.APPLICATION_JSON_VALUE)
    @ResponseBody
    public Map<String, Object> getSyncStatus() {
        Map<String, Object> result = new LinkedHashMap<>();

        if (!Context.isAuthenticated()) {
            result.put("status", "error");
            result.put("message", "Authentication required");
            return result;
        }

        try {
            DbSessionFactory sf = Context.getRegisteredComponents(DbSessionFactory.class).get(0);
            final Map<String, Object> tables = new LinkedHashMap<>();

            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    // ETL data lives in the tenant-specific schema <openmrs-db>_etl.
                    // Resolve the connected database name and build the schema name,
                    // matching CONCAT(DATABASE(),'_etl') used by the ETL procedures.
                    String etlDb;
                    try (Statement dbStmt = conn.createStatement();
                         ResultSet dbRs = dbStmt.executeQuery("SELECT DATABASE()")) {
                        String dbName = dbRs.next() ? dbRs.getString(1) : null;
                        if (dbName == null) {
                            throw new SQLException("Could not resolve the connected database name (DATABASE() returned NULL)");
                        }
                        etlDb = dbName + "_etl";
                    }
                    String sql = "SELECT table_name, sync_status, last_sync, duration_ms, records_processed " +
                                 "FROM `" + etlDb + "`.etl_sync_log ORDER BY table_name";
                    try (Statement stmt = conn.createStatement();
                         ResultSet rs = stmt.executeQuery(sql)) {
                        while (rs.next()) {
                            Map<String, Object> row = new LinkedHashMap<>();
                            row.put("syncStatus", rs.getString("sync_status"));
                            row.put("lastSync", rs.getString("last_sync"));
                            row.put("durationMs", rs.getObject("duration_ms"));
                            row.put("recordsProcessed", rs.getObject("records_processed"));
                            tables.put(rs.getString("table_name"), row);
                        }
                    }
                }
            });

            result.put("status", "success");
            result.put("tables", tables);
        } catch (Exception e) {
            log.error("Failed to read ETL sync status", e);
            result.put("status", "error");
            result.put("message", e.getMessage());
        }

        return result;
    }
}
