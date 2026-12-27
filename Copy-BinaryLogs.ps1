<#
.SYNOPSIS
  Copies finished binary logs to the archive and the second copy. Run it every 15 minutes:
  that interval is the most work you can lose if the database server is destroyed.
.DESCRIPTION
  It also looks at the state of the backups, so an alert is sent when the daily job stops running.
.PARAMETER ConfigPath
  The settings file. config.psd1 beside this script if left out.
#>
[CmdletBinding()]
param([string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$config = Import-BackupConfig $ConfigPath
$failures = @()
try {
    $result = Copy-BinaryLog $config
    Write-Host "Copied $($result.Copied) log(s). Changes are safe up to $($result.CopiedThroughUtc)"
} catch { $failures += "Copying binary logs failed. $($_.Exception.Message)" }
try { Sync-SecondCopy $config -LogsOnly } catch { $failures += "The second copy failed. $($_.Exception.Message)" }
foreach ($failure in $failures) { Write-BackupLog $config $failure }
# During a backup the newest one is not checked yet, which is no reason for an alert.
if ($failures -or -not (Test-BackupRunning $config)) {
    Send-BackupAlert $config -Name 'logs' -Problems ($failures + (Get-BackupStatus $config).Problems)
}
if ($failures) { exit 1 }
