package org.openmrs.module.ethiopiaemretl.task;

import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.hibernate.Transaction;
import org.hibernate.jdbc.Work;
import org.openmrs.api.context.Context;
import org.openmrs.api.db.hibernate.DbSessionFactory;
import org.openmrs.module.ethiopiaemretl.EtlSyncLog;
import org.openmrs.scheduler.tasks.AbstractTask;

import java.sql.CallableStatement;
import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.Map;

/**
 * Scheduled task that refreshes the per-tenant ETL tables by calling
 * sp_populate_all_etl() on the same connection used by OpenMRS. The procedure
 * derives its target schema as CONCAT(DATABASE(), '_etl') and cross-queries
 * from the connected tenant's raw OpenMRS tables into that schema.
 *
 */
public class RefreshEtlTablesTask extends AbstractTask {

    private final Log log = LogFactory.getLog(getClass());

    @Override
    public void execute() {
        log.info("EthiopiaEMR ETL: starting scheduled ETL refresh");
        Context.openSession();

        DbSessionFactory sf = Context.getRegisteredComponents(DbSessionFactory.class).get(0);
        Transaction tx = null;
        try {
            tx = sf.getHibernateSessionFactory().getCurrentSession().beginTransaction();
            final Transaction finalTx = tx;
            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    // Disable ONLY_FULL_GROUP_BY for this session — the ETL procedures
                    // use GROUP BY patterns that require this relaxation (same as KenyaEMR).
                    try (Statement stmt = conn.createStatement()) {
                        stmt.execute("SET SESSION sql_mode = ''");
                    }
                    try (CallableStatement cs = conn.prepareCall("{call sp_populate_all_etl()}")) {
                        cs.execute();
                    }
                }
            });
            finalTx.commit();
            log.info("EthiopiaEMR ETL: refresh complete");
            logTablesNotLoaded(sf);
        } catch (Exception e) {
            if (tx != null) {
                try { tx.rollback(); } catch (Exception ignored) {}
            }
            log.error("EthiopiaEMR ETL: refresh failed", e);
        } finally {
            Context.closeSession();
        }
    }

    /** Logs a warning naming each table the run did not load, with the reason. */
    private void logTablesNotLoaded(DbSessionFactory sf) {
        try {
            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    Map<String, Map<String, Object>> notLoaded = EtlSyncLog.notLoaded(conn);
                    if (!notLoaded.isEmpty()) {
                        log.warn("EthiopiaEMR ETL: " + notLoaded.size() + " table(s) not loaded: "
                                + EtlSyncLog.describe(notLoaded));
                    }
                }
            });
        } catch (RuntimeException e) {
            log.warn("EthiopiaEMR ETL: could not read etl_sync_log", e);
        }
    }
}
