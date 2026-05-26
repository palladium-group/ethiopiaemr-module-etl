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

<!-- Confirmation modal for Recreate Tables -->
<div id="confirm-modal-overlay" style="display:none; position:fixed; top:0; left:0; width:100%; height:100%; background:rgba(0,0,0,0.5); z-index:9999;">
    <div style="position:absolute; top:50%; left:50%; transform:translate(-50%,-50%); background:#fff; border-radius:4px; padding:24px; width:420px; max-width:90%; box-shadow:0 4px 20px rgba(0,0,0,0.3);">
        <h3 style="margin:0 0 12px; color:#c0392b;">Warning: Destructive Operation</h3>
        <p style="margin:0 0 8px; font-size:14px;">This will <strong>DROP and rebuild</strong> all ETL tables, then fully repopulate them from scratch.</p>
        <p style="margin:0 0 20px; font-size:14px;">This can take several minutes and reports will be incomplete until it finishes.</p>
        <p style="margin:0 0 20px; font-size:14px; font-weight:bold;">Are you sure you want to continue?</p>
        <div style="display:flex; justify-content:flex-end; gap:10px;">
            <button id="modal-cancel-btn" style="padding:8px 18px; cursor:pointer; background:#e0e0e0; border:none; border-radius:3px; font-size:14px;">Cancel</button>
            <button id="modal-confirm-btn" style="padding:8px 18px; cursor:pointer; background:#c0392b; color:#fff; border:none; border-radius:3px; font-size:14px;">Yes, Recreate Tables</button>
        </div>
    </div>
</div>

<style>
#log_table td { padding: 5px 8px; height: 30px; border-bottom: 1px solid #ddd; }
#log_table tr:nth-child(even) { background-color: #f2f2f2; }
.status-success { color: green; font-weight: bold; }
.status-error   { color: red;   font-weight: bold; }
</style>

<script>
// Pure vanilla JS - no jQuery dependency. The UI Framework's ui.resourceLinks()
// does not load jQuery unless explicitly requested, so relying on it threw a
// ReferenceError that silently killed all button handlers.
// NOTE: do NOT use backslash-n escapes in string literals here - the GSP/Groovy
// template processor converts them to real newlines, breaking the JS string.

// Derive the OpenMRS context path from the current URL (page served under /<ctx>/ethiopiaemretl/...).
var CONTEXT_PATH = (function() {
    var seg = window.location.pathname.split('/')[1];
    return seg ? ('/' + seg) : '/openmrs';
})();

function el(id) { return document.getElementById(id); }

function setButtonsDisabled(disabled) {
    el('btn-refresh').disabled = disabled;
    el('btn-recreate').disabled = disabled;
}

function ajax(method, path, onSuccess, onError) {
    var xhr = new XMLHttpRequest();
    xhr.open(method, CONTEXT_PATH + path, true);
    xhr.setRequestHeader('Accept', 'application/json');
    xhr.onreadystatechange = function() {
        if (xhr.readyState !== 4) return;
        if (xhr.status >= 200 && xhr.status < 300) {
            var data;
            try { data = JSON.parse(xhr.responseText); }
            catch (e) { onError && onError('Invalid JSON response'); return; }
            onSuccess(data);
        } else {
            onError && onError('HTTP ' + xhr.status);
        }
    };
    xhr.send();
}

var EtlSync = {

    loadStatus: function() {
        ajax('GET', '/ws/rest/v1/ethiopiaemretl/sync/status', function(data) {
            var tbody = el('log-body');
            tbody.innerHTML = '';
            if (!data.tables || Object.keys(data.tables).length === 0) {
                tbody.innerHTML = '<tr><td colspan="4" style="padding:8px;color:#999;font-style:italic;">No record found. Please refresh for details</td></tr>';
                return;
            }
            Object.keys(data.tables).forEach(function(tableName) {
                var info = data.tables[tableName];
                var statusClass = info.syncStatus === 'success' ? 'status-success' : 'status-error';
                var tr = document.createElement('tr');
                tr.innerHTML =
                    '<td>' + tableName + '</td>' +
                    '<td>' + (info.lastSync || '-') + '</td>' +
                    '<td>' + (info.stopTime || '-') + '</td>' +
                    '<td class="' + statusClass + '">' + (info.syncStatus || '-') + '</td>';
                tbody.appendChild(tr);
            });
        }, function() {
            el('log-body').innerHTML = '<tr><td colspan="4" style="padding:8px;">Failed to load status.</td></tr>';
        });
    },

    triggerSync: function() {
        setButtonsDisabled(true);
        el('msgSpan').textContent = 'Refreshing ETL Tables';
        el('msg').textContent = '';
        el('showStatus').style.display = '';

        ajax('POST', '/ws/rest/v1/ethiopiaemretl/sync', function(data) {
            el('showStatus').style.display = 'none';
            if (data.status === 'success') {
                el('msg').style.color = 'green';
                el('msg').textContent = 'ETL tables refreshed successfully';
            } else {
                el('msg').style.color = 'red';
                el('msg').textContent = 'Sync failed: ' + data.message;
            }
            setButtonsDisabled(false);
            EtlSync.loadStatus();
        }, function(err) {
            el('showStatus').style.display = 'none';
            el('msg').style.color = 'red';
            el('msg').textContent = 'There was an error refreshing ETL tables. (' + err + ')';
            setButtonsDisabled(false);
        });
    },

    recreateTables: function() {
        el('confirm-modal-overlay').style.display = '';
        el('modal-cancel-btn').onclick = function() {
            el('confirm-modal-overlay').style.display = 'none';
        };
        el('modal-confirm-btn').onclick = function() {
            el('confirm-modal-overlay').style.display = 'none';
            EtlSync._doRecreate();
        };
    },

    _doRecreate: function() {
        setButtonsDisabled(true);
        el('msgSpan').textContent = 'Recreating ETL Tables';
        el('msg').textContent = '';
        el('showStatus').style.display = '';

        ajax('POST', '/ws/rest/v1/ethiopiaemretl/recreate', function(data) {
            el('showStatus').style.display = 'none';
            if (data.status === 'success') {
                el('msg').style.color = 'green';
                el('msg').textContent = 'ETL tables recreated successfully';
            } else {
                el('msg').style.color = 'red';
                el('msg').textContent = 'Recreate failed: ' + data.message;
            }
            setButtonsDisabled(false);
            EtlSync.loadStatus();
        }, function(err) {
            el('showStatus').style.display = 'none';
            el('msg').style.color = 'red';
            el('msg').textContent = 'There was an error recreating ETL tables. (' + err + ')';
            setButtonsDisabled(false);
        });
    }
};

// DOMContentLoaded may have already fired by the time UI Framework injects this script
// into the page body, so call directly as well as register the event as a fallback.
(function() {
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', function() { EtlSync.loadStatus(); });
    } else {
        EtlSync.loadStatus();
    }
})();
</script>
