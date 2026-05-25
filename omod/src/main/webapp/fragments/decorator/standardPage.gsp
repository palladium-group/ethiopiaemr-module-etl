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
        .ke-page-container { padding: 20px; max-width: 1200px; margin: 0 auto; }
    </style>
    <%= ui.resourceLinks() %>
    <script type="text/javascript" src="/openmrs/csrfguard"></script>
</head>
<body>
<div id="emr-header">
    <span class="emr-title">EthiopiaEMR</span>
    <a href="/openmrs/index.htm">&#8592; Home</a>
</div>
<div class="ke-page-container">
    <%= config.content %>
</div>
</body>
</html>
