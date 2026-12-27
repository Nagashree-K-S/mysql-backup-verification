<#
.SYNOPSIS
  Finds statements in the archived binary logs, with the position just before each one.
.EXAMPLE
  .\Find-LogEvent.ps1 -Pattern 'DROP TABLE'
.EXAMPLE
  .\Find-LogEvent.ps1 -Pattern 'DELETE FROM `shop`.`orders`' -Since '2026-12-23 09:00:00' -IncludeRows
.PARAMETER Pattern
  A regular expression.
.PARAMETER Since
  UTC time to start from.
.PARAMETER IncludeRows
  Also searches INSERT, UPDATE and DELETE. Slow on a busy server, so use it with -Since.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Pattern, [string]$Since, [switch]$IncludeRows, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$config = Import-BackupConfig $ConfigPath
# If the source is down, the logs copied earlier can still be searched.
try { $null = Copy-BinaryLog $config } catch { Write-Warning "The newest logs could not be copied, so only the archive is searched. $($_.Exception.Message)" }
Find-LogEvent $config -Pattern $Pattern -Since $Since -IncludeRows:$IncludeRows
