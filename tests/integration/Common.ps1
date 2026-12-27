# Shared by the test groups. Each group gets its own MySQL source server and folder.
param([string]$MySqlBin, [string]$ShellBin)
$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
Import-Module (Join-Path $project 'src/BackupTools/BackupTools.psd1') -Force
$script:tools = [pscustomobject]@{ MySqlBin = $MySqlBin; ShellBin = $ShellBin }
$script:folder = Join-Path ([IO.Path]::GetTempPath()) ('mbv ' + [guid]::NewGuid().ToString('N').Substring(0, 8))   # the space is deliberate

function Test-That([string]$Name, $Condition, [string]$Detail = '') {
    # Only a real $true passes.
    if ($Condition -is [bool] -and $Condition) { Write-Output "PASS|$Name" } else { Write-Output "FAIL|$Name. $($Detail -replace '\s+', ' ')" }
}
function Test-Failure([string]$Name, [scriptblock]$Action, [string]$Message) {
    try { $null = & $Action 6>$null; Write-Output "FAIL|$Name. No error was raised" }
    catch { Test-That $Name ($_.Exception.Message -like "*$Message*") $_.Exception.Message }
}
function New-TestSource([string]$Settings = '') {
    $null = New-Item -ItemType Directory -Path $script:folder
    $script:source = Start-IsolatedServer $tools (Join-Path $folder 'source') -Admin 'dba' -ExtraSettings "server_id=7`nlog_bin=binlog`n$Settings"
    $null = Sql (Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'sample.sql'))
    $script:configPath = Join-Path $folder 'config.psd1'
    & (Join-Path $project 'Initialize-Backup.ps1') -AdminConnection $source.Connection -BackupRoot (Join-Path $folder 'backups') -MySqlBin $MySqlBin -ShellBin $ShellBin -ConfigPath $configPath 6>$null
    $script:config = Import-BackupConfig $configPath
    $config.MinFreeGB = 1
}
function Sql([string]$Text) { return Invoke-Sql $tools $source.Connection $Text }
function Remove-TestSource {
    if ($script:source) { Stop-IsolatedServer $tools $source }
    if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
}
