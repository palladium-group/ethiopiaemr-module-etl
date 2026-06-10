# EthiopiaEMR ETL Module

An OpenMRS module that installs and maintains the ETL (Extract–Transform–Load) database schema for EthiopiaEMR, developed and maintained by [Palladium](https://www.thepalladiumgroup.com).

---

## Background

The EthiopiaEMR ETL Module pre-aggregates clinical data from the transactional OpenMRS database into a dedicated flat-table schema. This separation keeps reporting queries fast and ensures the live patient database is never burdened by complex analytical queries.

The ETL schema is **per-tenant**: its name is derived at runtime as `<openmrs-db>_etl` (e.g. `openmrs_adama` → `openmrs_adama_etl`) via `CONCAT(DATABASE(), '_etl')`. Because every tenant runs the procedures on its own OpenMRS connection, each tenant writes into its own isolated ETL schema with no per-tenant configuration. (Previously a single shared `ethiopiaemr_etl` schema was used, which caused tenants to overwrite each other's data.)

On startup, the module uses Liquibase to install the stored procedures, and the activator calls `sp_init_etl()` to create the tenant's `<db>_etl` schema and flat tables. A scheduled background task then runs periodically to keep the flat tables up to date incrementally. An administration page is also provided for manual control — allowing a full table recreation or an on-demand incremental refresh at any time.

The ETL layer is a prerequisite for the **EthiopiaEMR Reports Module**, which reads exclusively from the flat tables produced here.

---

## Requirements

- **OpenMRS Platform:** 2.0.0 or higher
- **Java:** 8 or higher
- **Maven:** 3.6+

### Required OpenMRS modules

| Module | Version |
|---|---|
| `org.openmrs.module.appframework` | any compatible |

---

## Startup / Setup Guide

### 1. Clone and build

```bash
git clone https://github.com/Palladium-hub/ethiopiaemr-module-etl.git
cd ethiopiaemr-module-etl
mvn clean package -DskipTests
```

The built artifact is at:

```
omod/target/ethiopiaemretl-omod-1.0.0-SNAPSHOT.omod
```

### 2. Install this module

1. Log into OpenMRS as an administrator
2. Navigate to `Admin > Manage Modules`
3. Click **Add or Upgrade Module** and upload `ethiopiaemretl-omod-1.0.0-SNAPSHOT.omod`
4. OpenMRS will restart the module automatically

Alternatively, copy the `.omod` directly into the modules directory and restart OpenMRS:

```bash
cp omod/target/ethiopiaemretl-omod-1.0.0-SNAPSHOT.omod \
   /path/to/openmrs/data/modules/
```

> **Note for Docker deployments:** The OMOD must be placed in both the distribution modules directory and the runtime data modules directory, and the container restarted, for the new version to take effect.

### 3. Initial ETL load

On first install, Liquibase installs the stored procedures and the module activator creates the per-tenant `<db>_etl` schema and flat tables. However, the flat tables will be empty until a sync is triggered.

To perform the initial full load:

1. Navigate to `EthiopiaEMR > ETL Administration`
2. Click **Recreate Tables** — this drops and rebuilds all ETL flat tables then fully repopulates them from the current OpenMRS data. This can take several minutes depending on patient volume.

After the initial load, the scheduled task handles incremental updates automatically. You can also trigger an incremental sync at any time by clicking **Refresh Tables**.

### 4. Scheduled sync

The module registers a scheduler task at startup that runs an incremental ETL refresh on a regular interval. The task reads the last successful sync timestamp from the `etl_sync_log` table and processes only records created or modified since then.

No manual configuration is required — the task is registered automatically via Liquibase on first install.

### 5. Grant user privileges

Users who need access to the ETL Administration page require the following privilege:

| Privilege | Purpose |
|---|---|
| `System Developer` or equivalent admin role | Access the ETL Administration page |

---

## Developer Guide

### Module structure

```
ethiopiaemr-module-etl/
├── api/                              # Core logic (no web dependencies)
│   └── src/main/
│       ├── java/
│       │   └── org/openmrs/module/ethiopiaemretl/
│       │       ├── EthiopiaEmrEtlActivator.java    # Module lifecycle
│       │       └── task/
│       │           └── RefreshEtlTablesTask.java   # Scheduled sync task
│       └── resources/
│           └── (no ETL resources — all SQL lives in omod/src)
├── omod/                             # Web layer (Spring MVC, GSP pages)
│   └── src/main/
│       ├── java/
│       │   └── org/openmrs/module/ethiopiaemretl/web/controller/
│       │       └── EtlSyncController.java          # REST endpoints for manual sync
│       ├── resources/
│       │   ├── liquibase.xml                       # Procedure install (loaded by OpenMRS)
│       │   └── sql/
│       │       ├── functions/                      # SQL function definitions
│       │       └── procedures/                     # Stored procedure definitions (incl. sp_init_etl)
│       └── webapp/pages/etl/
│           └── sync.gsp                            # ETL Administration UI page
```

> **Note:** All ETL SQL and the Liquibase changelog live in `omod/src/main/resources`. OpenMRS loads them from there; the `api` module contains only Java.

### REST API

The module exposes REST endpoints under `/ws/rest/v1/ethiopiaemretl/` for programmatic control:

| Method | Path | Description |
|---|---|---|
| `POST` | `/sync` | Trigger an incremental ETL refresh |
| `POST` | `/recreate` | Drop, rebuild, and fully repopulate all ETL tables |
| `GET` | `/sync/status` | Return the current sync status from `etl_sync_log` |

### Adding a new ETL table

1. **Add the table to `sp_init_etl`** — add a `CREATE TABLE IF NOT EXISTS` for the new flat table (built via dynamic SQL against ``` `', etl_db, '`.your_table ```) with its full current column set. To add a column to an existing table later, extend this `CREATE TABLE` and bump the changeset so fresh tenants get it; migrate already-deployed tenant schemas with a separate idempotent step.
2. **Write the populate procedure** — create a new stored procedure in `omod/src/main/resources/sql/procedures/` that accepts a `last_sync` datetime parameter and performs an upsert into the new flat table.
3. **Register in the master procedure** — add a `CALL` to the new procedure inside `sp_populate_all_etl`.
4. **Add a Liquibase changeset** — add an `sqlFile` entry in `liquibase.xml` pointing to the new procedure file, with `runOnChange="true"`.
5. Build and redeploy the module, then trigger a **Recreate Tables** to initialise the new table.

The ETL target schema is per-tenant and is **not** known at write time, so every procedure derives it as `SET etl_db = CONCAT(DATABASE(), '_etl');` and references ETL tables through dynamic SQL (`PREPARE`/`EXECUTE`) — e.g. `` CONCAT('INSERT INTO `', etl_db, '`.your_table ...') ``. Reads from the raw OpenMRS source use **unqualified table names** (e.g. `FROM person`, not `FROM openmrs.person`) so they run against whichever database OpenMRS is connected to.

---

## Maintainer

[Palladium](https://www.thepalladiumgroup.com) — issues and pull requests welcome via the [GitHub repository](https://github.com/Palladium-hub/ethiopiaemr-module-etl).
