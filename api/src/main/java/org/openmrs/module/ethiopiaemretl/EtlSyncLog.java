package org.openmrs.module.ethiopiaemretl;

import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Reads the tenant's etl_sync_log, in the schema {@code <connected database>_etl}.
 */
public final class EtlSyncLog {

    /** The sync_status of a table that loaded. */
    public static final String SUCCESS = "success";

    private EtlSyncLog() {}

    /**
     * Every table's row, keyed by table name in name order, as syncStatus,
     * lastSync, durationMs, recordsProcessed and message.
     */
    public static Map<String, Map<String, Object>> tables(Connection conn) throws SQLException {
        Map<String, Map<String, Object>> tables = new LinkedHashMap<>();
        String sql = "SELECT table_name, sync_status, last_sync, duration_ms, records_processed, message " +
                     "FROM `" + etlSchema(conn) + "`.etl_sync_log ORDER BY table_name";
        try (Statement stmt = conn.createStatement();
             ResultSet rs = stmt.executeQuery(sql)) {
            while (rs.next()) {
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("syncStatus", rs.getString("sync_status"));
                row.put("lastSync", rs.getString("last_sync"));
                row.put("durationMs", rs.getObject("duration_ms"));
                row.put("recordsProcessed", rs.getObject("records_processed"));
                row.put("message", rs.getString("message"));
                tables.put(rs.getString("table_name"), row);
            }
        }
        return tables;
    }

    /**
     * The tables whose last run did not load them (sync_status other than
     * success), keyed by table name, as syncStatus and message.
     */
    public static Map<String, Map<String, Object>> notLoaded(Connection conn) throws SQLException {
        Map<String, Map<String, Object>> notLoaded = new LinkedHashMap<>();
        for (Map.Entry<String, Map<String, Object>> table : tables(conn).entrySet()) {
            if (!SUCCESS.equals(table.getValue().get("syncStatus"))) {
                Map<String, Object> row = new LinkedHashMap<>();
                row.put("syncStatus", table.getValue().get("syncStatus"));
                row.put("message", table.getValue().get("message"));
                notLoaded.put(table.getKey(), row);
            }
        }
        return notLoaded;
    }

    /** One line per table not loaded: {@code name (status): message}, joined by "; ". */
    public static String describe(Map<String, Map<String, Object>> notLoaded) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, Map<String, Object>> table : notLoaded.entrySet()) {
            if (sb.length() > 0) {
                sb.append("; ");
            }
            sb.append(table.getKey()).append(" (").append(table.getValue().get("syncStatus")).append(")");
            Object message = table.getValue().get("message");
            if (message != null) {
                sb.append(": ").append(message);
            }
        }
        return sb.toString();
    }

    private static String etlSchema(Connection conn) throws SQLException {
        try (Statement stmt = conn.createStatement();
             ResultSet rs = stmt.executeQuery("SELECT DATABASE()")) {
            String db = rs.next() ? rs.getString(1) : null;
            if (db == null) {
                throw new SQLException("Could not resolve the connected database name (DATABASE() returned NULL)");
            }
            return db + "_etl";
        }
    }
}
