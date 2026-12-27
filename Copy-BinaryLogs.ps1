<#
.SYNOPSIS
  Copies finished binary logs to the archive. Run it every 15 minutes: that interval
  is the most work you can lose if the database server is destroyed.
#>
[CmdletBinding()]
param([string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools.psm1') -Force
$config = Import-BackupConfig $ConfigPath
try {
    $result = Copy-BinaryLog $config
    Write-Host "Copied $($result.Copied) log(s). Changes are safe up to $($result.CopiedThroughUtc)"
} catch {
    Write-BackupLog $config "Copying binary logs FAILED. $($_.Exception.Message)"
    exit 1
}
