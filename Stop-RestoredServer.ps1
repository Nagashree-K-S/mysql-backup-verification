<#
.SYNOPSIS
  Stops a server started by Restore-MySql.ps1. Its files are kept.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Directory, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$config = Import-BackupConfig $ConfigPath
$Directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
$connection = Join-Path $Directory 'client.cnf'
# Only a restored server has this account, so another server cannot be stopped by mistake.
if (-not (Test-Path -LiteralPath $connection) -or -not (Select-String -LiteralPath $connection -Pattern '^user=restore_admin$' -Quiet)) { throw "$Directory is not a restored server" }
$null = Invoke-Sql $config $connection 'SHUTDOWN'
Write-Host "Stopped. The files are still in $Directory"
