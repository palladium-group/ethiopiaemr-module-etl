<%
    ui.decorateWith("ethiopiaemretl", "standardPage", [pageTitle: "ETL Administration"])
%>

<div id="etl-sync-page">
    <h2>EthiopiaEMR ETL — Administration</h2>
    <p class="description">
        Refresh Tables syncs clinical data from OpenMRS into the ETL tables used by reports;
        only records created or modified since the last sync are processed.
        Recreate Tables drops and rebuilds all ETL tables, then fully repopulates them from scratch.
    </p>

    <div id="sync-controls">
        <button id="btn-sync-now" class="btn btn-primary" onclick="EtlSync.triggerSync()">
            Refresh Tables
        </button>
        <button id="btn-recreate" class="btn btn-danger" onclick="EtlSync.recreateTables()">
            Recreate Tables
        </button>
        <button id="btn-refresh-status" class="btn btn-default" onclick="EtlSync.loadStatus()">
            Refresh Status
        </button>
    </div>

    <div id="sync-message" style="display:none;" class="alert"></div>

    <div id="sync-spinner" style="display:none;">
        <img src="${ui.resourceLink('uicommons', 'images/spinner.gif')}" alt="Syncing..." />
        <span>Sync in progress, please wait...</span>
    </div>

    <h3>Last Sync Status</h3>
    <table id="sync-status-table" class="table table-striped">
        <thead>
            <tr>
                <th>Table</th>
                <th>Last Sync</th>
                <th>Status</th>
                <th>Records Processed</th>
                <th>Duration (ms)</th>
            </tr>
        </thead>
        <tbody id="sync-status-body">
            <tr><td colspan="5">Loading...</td></tr>
        </tbody>
    </table>
</div>

<style>
    #etl-sync-page { padding: 20px; max-width: 900px; }
    #etl-sync-page h2 { margin-bottom: 8px; }
    .description { color: #666; margin-bottom: 20px; }
    #sync-controls { margin-bottom: 16px; }
    #sync-controls button { margin-right: 10px; }
    #sync-message { margin: 12px 0; }
    #sync-spinner { margin: 12px 0; font-size: 14px; }
    #sync-spinner img { vertical-align: middle; margin-right: 8px; }
    .table th { background: #f5f5f5; }
    .status-success { color: green; font-weight: bold; }
    .status-error   { color: red;   font-weight: bold; }
    .never-synced   { color: #999;  font-style: italic; }
</style>

<script>
var EtlSync = {
    statusUrl: '${ui.actionLink("ethiopiaemretl", "etl/sync", "getStatus")}',
    syncUrl:   '${ui.actionLink("ethiopiaemretl", "etl/sync", "triggerSync")}',

    loadStatus: function() {
        jQuery.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/sync/status',
            type: 'GET',
            dataType: 'json',
            success: function(data) {
                var tbody = jQuery('#sync-status-body');
                tbody.empty();
                if (!data.tables || Object.keys(data.tables).length === 0) {
                    tbody.append('<tr><td colspan="5" class="never-synced">No sync has been run yet.</td></tr>');
                    return;
                }
                jQuery.each(data.tables, function(tableName, info) {
                    var statusClass = info.syncStatus === 'success' ? 'status-success' : 'status-error';
                    var lastSync = info.lastSync || '<span class="never-synced">Never</span>';
                    tbody.append(
                        '<tr>' +
                        '<td>' + tableName + '</td>' +
                        '<td>' + lastSync + '</td>' +
                        '<td class="' + statusClass + '">' + (info.syncStatus || '-') + '</td>' +
                        '<td>' + (info.recordsProcessed !== null ? info.recordsProcessed : '-') + '</td>' +
                        '<td>' + (info.durationMs !== null ? info.durationMs : '-') + '</td>' +
                        '</tr>'
                    );
                });
            },
            error: function() {
                jQuery('#sync-status-body').html('<tr><td colspan="5">Failed to load status.</td></tr>');
            }
        });
    },

    triggerSync: function() {
        var btn = jQuery('#btn-sync-now');
        btn.prop('disabled', true);
        jQuery('#sync-spinner').show();
        jQuery('#sync-message').hide();

        jQuery.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/sync',
            type: 'POST',
            dataType: 'json',
            success: function(data) {
                var msg = jQuery('#sync-message');
                if (data.status === 'success') {
                    msg.removeClass('alert-danger').addClass('alert-success');
                    msg.text('Sync completed successfully in ' + data.durationMs + 'ms.');
                } else {
                    msg.removeClass('alert-success').addClass('alert-danger');
                    msg.text('Sync failed: ' + data.message);
                }
                msg.show();
                EtlSync.loadStatus();
            },
            error: function(xhr) {
                jQuery('#sync-message')
                    .removeClass('alert-success').addClass('alert-danger')
                    .text('Sync request failed: ' + xhr.statusText)
                    .show();
            },
            complete: function() {
                btn.prop('disabled', false);
                jQuery('#sync-spinner').hide();
            }
        });
    },

    recreateTables: function() {
        if (!confirm('This will DROP and rebuild all ETL tables, then fully repopulate them from scratch. ' +
                     'This can take several minutes and reports will be incomplete until it finishes.\n\n' +
                     'Are you sure you want to recreate all ETL tables?')) {
            return;
        }

        var btn = jQuery('#btn-recreate');
        btn.prop('disabled', true);
        jQuery('#btn-sync-now').prop('disabled', true);
        jQuery('#sync-spinner').show();
        jQuery('#sync-message').hide();

        jQuery.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/recreate',
            type: 'POST',
            dataType: 'json',
            success: function(data) {
                var msg = jQuery('#sync-message');
                if (data.status === 'success') {
                    msg.removeClass('alert-danger').addClass('alert-success');
                    msg.text('Tables recreated and repopulated successfully in ' + data.durationMs + 'ms.');
                } else {
                    msg.removeClass('alert-success').addClass('alert-danger');
                    msg.text('Recreate failed: ' + data.message);
                }
                msg.show();
                EtlSync.loadStatus();
            },
            error: function(xhr) {
                jQuery('#sync-message')
                    .removeClass('alert-success').addClass('alert-danger')
                    .text('Recreate request failed: ' + xhr.statusText)
                    .show();
            },
            complete: function() {
                btn.prop('disabled', false);
                jQuery('#btn-sync-now').prop('disabled', false);
                jQuery('#sync-spinner').hide();
            }
        });
    },

    init: function() {
        EtlSync.loadStatus();
    }
};

jQuery(document).ready(function() { EtlSync.init(); });
</script>
