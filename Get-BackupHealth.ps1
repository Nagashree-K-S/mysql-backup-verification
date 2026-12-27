<#
.SYNOPSIS
  Tells a person or a monitoring system whether the backups are healthy. Changes nothing on the source.
.DESCRIPTION
  Exit code 0 means healthy, 1 means attention is needed, 2 means the state could not be read.
.PARAMETER Json
  Writes JSON instead of text.
.PARAMETER ConfigPath
  The settings file. config.psd1 beside this script if left out.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File Get-BackupHealth.ps1 -Json
#>
[CmdletBinding()]
param([switch]$Json, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
try {
    if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
    Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
    $status = Get-BackupStatus (Import-BackupConfig $ConfigPath)
} catch {
    if ($Json) { [ordered]@{ healthy = $false; problems = @($_.Exception.Message); recoverableToUtc = $null } | ConvertTo-Json }
    else { "UNKNOWN: $($_.Exception.Message)" }
    exit 2
}
if ($Json) { [ordered]@{ healthy = $status.Healthy; problems = $status.Problems; recoverableToUtc = $status.RecoverableToUtc } | ConvertTo-Json }
elseif ($status.Healthy) { "OK: changes can be recovered up to $($status.RecoverableToUtc)" }
else { "ATTENTION: $($status.Problems -join '; ')" }
if (-not $status.Healthy) { exit 1 }
