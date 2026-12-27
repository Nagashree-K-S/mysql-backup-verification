<#
.SYNOPSIS
  Takes a full backup, restores it to prove it works, removes old ones, updates the
  second copy, writes the report and sends an alert if something is wrong.
  The exit code is 1 if anything needs attention.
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
    $id = New-FullBackup $config
    if ((Test-FullBackup $config -Id $id).Passed) { Remove-OldBackup $config }
} catch { $failures += "The backup job failed. $($_.Exception.Message)" }
# Runs after a failure too: older backups and new logs may still be waiting for their second copy.
try { Sync-SecondCopy $config } catch { $failures += "The second copy failed. $($_.Exception.Message)" }
foreach ($failure in $failures) { Write-BackupLog $config $failure }
# The report is written even after a failure, because that is when it matters most.
$status = Write-BackupReport $config
foreach ($problem in $status.Problems) { Write-BackupLog $config "Attention: $problem" }
Write-Host "Report: $(Join-Path $config.BackupRoot 'report.html')"
Send-BackupAlert $config -Name 'backup' -Problems ($failures + $status.Problems)
if ($failures -or -not $status.Healthy) { exit 1 }
