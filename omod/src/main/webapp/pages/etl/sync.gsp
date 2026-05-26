<%
    ui.decorateWith("ethiopiaemretl", "standardPage", [pageTitle: "ETL Administration"])
%>

<div class="ke-page-sidebar">
    <div class="ke-panel-frame">
        <div class="ke-panel-heading">Navigation</div>
        <a class="ke-panel-menu-item" href="/openmrs/spa/home">&#8592; Back to home</a>
    </div>
</div>

<div class="ke-page-content">
    <div>
        <h2 style="color:#2c5f7a; margin-top:0;">ETL Administration Page</h2>
    </div>

    <hr style="border:none; border-top:1px solid #ddd; margin:10px 0 16px;"/>

    <div id="sync-controls" style="display:flex; flex-wrap:wrap; gap:8px; margin-bottom:16px;">
        <button id="btn-refresh" style="height:43px; width:185px; cursor:pointer;" onclick="EtlSync.triggerSync()">
            &#x21BA; Refresh Tables
        </button>
        <button id="btn-recreate" style="height:43px; width:185px; cursor:pointer;" onclick="EtlSync.recreateTables()">
            &#x21A9; Recreate Tables
        </button>
    </div>

    <div id="showStatus" style="display:none; margin:10px 0; font-size:13px;">
        <span id="msgSpan"></span> &nbsp;&nbsp;
        <img src="${ui.resourceLink('uicommons', 'images/spinner.gif')}" style="vertical-align:middle;" />
    </div>
    <div id="msg" style="margin:8px 0; font-size:13px; font-weight:bold;"></div>

    <div>
        <h3 style="color:#2c5f7a;">History of ETL Operations (Last 10 entries)</h3>
        <table id="log_table" style="width:100%; border-collapse:collapse; font-size:13px;">
            <thead>
                <tr>
                    <th style="width:35%; padding:6px 8px; text-align:left; border-bottom:2px solid #4a7c9d; background:#e8f0f5;">Procedure</th>
                    <th style="width:20%; padding:6px 8px; text-align:left; border-bottom:2px solid #4a7c9d; background:#e8f0f5;">Start Time</th>
                    <th style="width:20%; padding:6px 8px; text-align:left; border-bottom:2px solid #4a7c9d; background:#e8f0f5;">End Time</th>
                    <th style="width:25%; padding:6px 8px; text-align:left; border-bottom:2px solid #4a7c9d; background:#e8f0f5;">Completion Status</th>
                </tr>
            </thead>
            <tbody id="log-body">
                <tr><td colspan="4" style="padding:8px; color:#999; font-style:italic;">No record found. Please refresh for details</td></tr>
            </tbody>
        </table>
    </div>

    <div id="dialog-1" title="Warning" style="display:none;">
        Similar request is running! Please wait for the process to complete.
    </div>
</div>

<style>
#log_table td { padding: 5px 8px; height: 30px; border-bottom: 1px solid #ddd; }
#log_table tr:nth-child(even) { background-color: #f2f2f2; }
.status-success { color: green; font-weight: bold; }
.status-error   { color: red;   font-weight: bold; }
</style>

<script>
var jq = jQuery;

var EtlSync = {

    loadStatus: function() {
        jq.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/sync/status',
            type: 'GET',
            dataType: 'json',
            success: function(data) {
                var tbody = jq('#log-body');
                tbody.empty();
                if (!data.tables || Object.keys(data.tables).length === 0) {
                    tbody.append('<tr><td colspan="4" style="padding:8px;color:#999;font-style:italic;">No record found. Please refresh for details</td></tr>');
                    return;
                }
                jq.each(data.tables, function(tableName, info) {
                    var statusClass = info.syncStatus === 'success' ? 'status-success' : 'status-error';
                    var row = '<tr>';
                    row += '<td>' + tableName + '</td>';
                    row += '<td>' + (info.lastSync || '-') + '</td>';
                    row += '<td>' + (info.stopTime || '-') + '</td>';
                    row += '<td class="' + statusClass + '">' + (info.syncStatus || '-') + '</td>';
                    row += '</tr>';
                    tbody.append(row);
                });
            },
            error: function() {
                jq('#log-body').html('<tr><td colspan="4" style="padding:8px;">Failed to load status.</td></tr>');
            }
        });
    },

    triggerSync: function() {
        jq('#btn-refresh').prop('disabled', true);
        jq('#btn-recreate').prop('disabled', true);
        jq('#msgSpan').text('Refreshing ETL Tables');
        jq('#msg').text('');
        jq('#showStatus').show();

        jq.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/sync',
            type: 'POST',
            dataType: 'json',
            success: function(data) {
                jq('#showStatus').hide();
                if (data.status === 'success') {
                    jq('#msg').css('color', 'green').text('ETL tables refreshed successfully');
                } else {
                    jq('#msg').css('color', 'red').text('Sync failed: ' + data.message);
                }
                EtlSync.loadStatus();
            },
            error: function(xhr, status, err) {
                jq('#showStatus').hide();
                jq('#msg').css('color', 'red').text('There was an error refreshing ETL tables. (' + err + ')');
            },
            complete: function() {
                jq('#btn-refresh').prop('disabled', false);
                jq('#btn-recreate').prop('disabled', false);
            }
        });
    },

    recreateTables: function() {
        if (!confirm('This will DROP and rebuild all ETL tables, then fully repopulate them from scratch. ' +
                     'This can take several minutes and reports will be incomplete until it finishes.\n\nAre you sure?')) {
            return;
        }

        jq('#btn-refresh').prop('disabled', true);
        jq('#btn-recreate').prop('disabled', true);
        jq('#msgSpan').text('Recreating ETL Tables');
        jq('#msg').text('');
        jq('#showStatus').show();

        jq.ajax({
            url: '/' + OPENMRS_CONTEXT_PATH + '/ws/rest/v1/ethiopiaemretl/recreate',
            type: 'POST',
            dataType: 'json',
            success: function(data) {
                jq('#showStatus').hide();
                if (data.status === 'success') {
                    jq('#msg').css('color', 'green').text('ETL tables recreated successfully');
                } else {
                    jq('#msg').css('color', 'red').text('Recreate failed: ' + data.message);
                }
                EtlSync.loadStatus();
            },
            error: function(xhr, status, err) {
                jq('#showStatus').hide();
                jq('#msg').css('color', 'red').text('There was an error recreating ETL tables. (' + err + ')');
            },
            complete: function() {
                jq('#btn-refresh').prop('disabled', false);
                jq('#btn-recreate').prop('disabled', false);
            }
        });
    }
};

jq(document).ready(function() { EtlSync.loadStatus(); });
</script>
