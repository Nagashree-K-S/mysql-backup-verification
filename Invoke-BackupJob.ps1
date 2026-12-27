<#
.SYNOPSIS
  Takes a full backup, restores it to prove it works, removes old ones and writes the report.
  The exit code is 1 if anything needs attention.
#>
[CmdletBinding()]
param([string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools.psm1') -Force
$config = Import-BackupConfig $ConfigPath
$failed = $false
try {
    $id = New-FullBackup $config
    if ((Test-FullBackup $config -Id $id).Passed) { Remove-OldBackup $config } else { $failed = $true }
} catch { $failed = $true; Write-BackupLog $config "Job FAILED. $($_.Exception.Message)" }
# The report is written even after a failure, because that is when it matters most.
$status = Write-BackupReport $config
foreach ($problem in $status.Problems) { Write-BackupLog $config "Attention: $problem" }
Write-Host "Report: $(Join-Path $config.BackupRoot 'report.html')"
if ($failed -or -not $status.Healthy) { exit 1 }
