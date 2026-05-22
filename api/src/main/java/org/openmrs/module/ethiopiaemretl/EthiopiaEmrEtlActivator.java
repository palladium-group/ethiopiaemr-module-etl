package org.openmrs.module.ethiopiaemretl;

import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.openmrs.module.BaseModuleActivator;

public class EthiopiaEmrEtlActivator extends BaseModuleActivator {

    private final Log log = LogFactory.getLog(getClass());

    @Override
    public void started() {
        log.info("EthiopiaEMR ETL module started — ETL schema installed via Liquibase, scheduler task registered");
    }

    @Override
    public void stopped() {
        log.info("EthiopiaEMR ETL module stopped");
    }
}
