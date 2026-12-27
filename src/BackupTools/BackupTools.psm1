# Loads the module. Each public function has its own file; private ones are grouped by subject.
# Works in Windows PowerShell 5.1 and PowerShell 7 on Windows.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:ModuleRoot = $PSScriptRoot
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:SystemSchemas = "'mysql','sys','information_schema','performance_schema'"
$script:SystemAccounts = "'mysql.sys','mysql.session','mysql.infoschema','restore_admin'"

foreach ($folder in 'Private', 'Public') {
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $folder) -Filter '*.ps1') { . $file.FullName }
}
