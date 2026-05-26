<!DOCTYPE html>
<html>
<head>
    <meta http-equiv="content-type" content="text/html; charset=UTF-8"/>
    <title><% if (config.pageTitle) { %>${ config.pageTitle } - EthiopiaEMR<% } else { %>EthiopiaEMR ETL<% } %></title>
    <style type="text/css">
        body { font-family: Arial, sans-serif; margin: 0; padding: 0; background: #f5f5f5; }
        #emr-header { background: #2c5f7a; color: white; padding: 10px 20px; display: flex; align-items: center; justify-content: space-between; }
        #emr-header .emr-title { font-size: 16px; font-weight: bold; }
        #emr-header a { color: #cde; text-decoration: none; font-size: 13px; }
        #emr-header a:hover { color: white; }
        .ke-page-container { padding: 20px; display: flex; gap: 16px; }

        /* Sidebar */
        .ke-page-sidebar { width: 200px; flex-shrink: 0; }
        .ke-panel-frame { border: 1px solid #c8d8e8; border-radius: 4px; background: white; margin-bottom: 16px; }
        .ke-panel-heading { background: #4a7c9d; color: white; padding: 7px 12px; font-weight: bold; font-size: 13px; border-radius: 3px 3px 0 0; }
        .ke-panel-menu-item { display: block; padding: 8px 12px; font-size: 13px; color: #2c5f7a; text-decoration: none; border-bottom: 1px solid #e8f0f5; }
        .ke-panel-menu-item:last-child { border-bottom: none; }
        .ke-panel-menu-item:hover { background: #f0f6fa; }
        .ke-panel-menu-item img { vertical-align: middle; margin-right: 6px; }

        /* Main content */
        .ke-page-content { flex: 1; }
    </style>
    <%= ui.resourceLinks() %>
    <script type="text/javascript" src="/openmrs/csrfguard"></script>
</head>
<body>
<div id="emr-header">
    <span class="emr-title">EthiopiaEMR</span>
    <a href="/openmrs/spa/home">&#8962; Home</a>
</div>
<div class="ke-page-container">
    <%= config.content %>
</div>
</body>
</html>
