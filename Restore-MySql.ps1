<#
.SYNOPSIS
  Rebuilds the database as it was at a chosen moment, on a new and separate server.
  The source server is never changed. The new server keeps running so that you
  can copy data out of it; stop it with Stop-RestoredServer.ps1.
.EXAMPLE
  .\Restore-MySql.ps1 -Directory D:\Restore\incident1 -StopAt '2026-12-23 09:14:00'
.EXAMPLE
  .\Restore-MySql.ps1 -Directory D:\Restore\incident1 -StopAtPosition binlog.000042:1834
.PARAMETER StopAt
  UTC time. Changes from that second onwards are left out.
.PARAMETER StopAtPosition
  Exact position, as shown by Find-LogEvent.ps1. Use this to stop just before one statement.
.PARAMETER BackupId
  Uses this backup, a folder name under full, instead of the newest verified one. It is used even if it
  failed verification, so check the result yourself.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Directory, [string]$StopAt, [string]$StopAtPosition, [switch]$Latest, [string]$BackupId, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$config = Import-BackupConfig $ConfigPath
$full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
$server = Restore-ToPoint $config -Directory $full -StopAt $StopAt -StopAtPosition $StopAtPosition -Latest:$Latest -BackupId $BackupId
Write-Host "Restored server: 127.0.0.1:$($server.Port), connection file $($server.Connection)"
