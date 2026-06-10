package org.openmrs.module.ethiopiaemretl;

import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.hibernate.jdbc.Work;
import org.openmrs.api.context.Context;
import org.openmrs.api.db.hibernate.DbSessionFactory;
import org.openmrs.module.BaseModuleActivator;
import org.openmrs.module.ModuleException;

import java.sql.CallableStatement;
import java.sql.Connection;
import java.sql.SQLException;

public class EthiopiaEmrEtlActivator extends BaseModuleActivator {

    private final Log log = LogFactory.getLog(getClass());

    @Override
    public void started() {
        // The ETL flat tables live in a per-tenant schema (CONCAT(DATABASE(),'_etl')),
        // a name Liquibase cannot resolve. sp_init_etl creates that schema and its
        // tables on the tenant's own connection, where DATABASE() resolves correctly.
        // Run it here so the schema exists before the first scheduled/triggered sync.
        try {
            DbSessionFactory sf = Context.getRegisteredComponents(DbSessionFactory.class).get(0);
            sf.getCurrentSession().doWork(new Work() {
                @Override
                public void execute(Connection conn) throws SQLException {
                    try (CallableStatement cs = conn.prepareCall("{call sp_init_etl()}")) {
                        cs.execute();
                    }
                }
            });
            log.info("EthiopiaEMR ETL module started — per-tenant ETL schema initialized, scheduler task registered");
        } catch (Exception e) {
            // Fail startup loudly: sp_init_etl typically fails because the app DB user
            // lacks CREATE/ALTER on its <db>_etl schema. Swallowing it would let the
            // module "start" while every later sync fails with an opaque error, so we
            // surface it here as a startup failure instead.
            throw new ModuleException("EthiopiaEMR ETL: failed to initialize the per-tenant ETL "
                    + "schema on startup. The app DB user needs CREATE + ALTER on its <db>_etl "
                    + "schema. ETL will not function until this is resolved.", e);
        }
    }

    @Override
    public void stopped() {
        log.info("EthiopiaEMR ETL module stopped");
    }
}
