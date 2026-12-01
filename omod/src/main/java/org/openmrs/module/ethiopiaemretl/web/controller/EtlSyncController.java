package org.openmrs.module.ethiopiaemretl.web.controller;

import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.hibernate.Transaction;
import org.hibernate.jdbc.Work;
import org.openmrs.api.context.Context;
import org.openmrs.api.db.hibernate.DbSessionFactory;
import org.openmrs.module.ethiopiaemretl.EtlSyncLog;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Controller;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestMethod;
import org.springframework.web.bind.annotation.ResponseBody;

import java.sql.CallableStatement;
import java.sql.Connection;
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

    /** The tables the last run did not load, as read by {@link EtlSyncLog#notLoaded}. */
    private Map<String, Map<String, Object>> notLoadedTables() {
        DbSessionFactory sf = Context.getRegisteredComponents(DbSessionFactory.class).get(0);
        final Map<String, Map<String, Object>> notLoaded = new LinkedHashMap<>();
        sf.getCurrentSession().doWork(new Work() {
            @Override
            public void execute(Connection conn) throws SQLException {
                notLoaded.putAll(EtlSyncLog.notLoaded(conn));
            }
        });
        return notLoaded;
    }

    /**
     * Puts status success, the message (naming any tables not loaded), durationMs
     * and notLoaded (table -> syncStatus, message) into the result. When the sync
     * log cannot be read, notLoaded is omitted.
     */
    private void putCompleted(Map<String, Object> result, String completedMessage, long start) {
        Map<String, Map<String, Object>> notLoaded;
        try {
            notLoaded = notLoadedTables();
        } catch (RuntimeException e) {
            log.warn("ETL completed but etl_sync_log could not be read", e);
            result.put("status", "success");
            result.put("message", completedMessage);
            result.put("durationMs", System.currentTimeMillis() - start);
            return;
        }
        result.put("status", "success");
        result.put("message", notLoaded.isEmpty()
                ? completedMessage
                : completedMessage + "; " + notLoaded.size() + " table(s) not loaded: " + EtlSyncLog.describe(notLoaded));
        result.put("durationMs", System.currentTimeMillis() - start);
        result.put("notLoaded", notLoaded);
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
            putCompleted(result, "ETL sync completed", start);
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
            putCompleted(result, "ETL tables recreated and repopulated", start);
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
            final Map<String, Map<String, Object>> tables = new LinkedHashMap<>();

            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    tables.putAll(EtlSyncLog.tables(conn));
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
