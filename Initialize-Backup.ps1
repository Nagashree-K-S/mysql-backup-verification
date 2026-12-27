<#
.SYNOPSIS
  Creates the backup account, the backup folder and config.psd1.
.PARAMETER AdminConnection
  Option file of an administrator, used once to create the account.
.PARAMETER AccountHost
  Where the backup job connects from, as MySQL sees it. Use localhost on the database server.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AdminConnection,
    [Parameter(Mandatory)][string]$BackupRoot,
    [string]$MySqlBin = 'C:\Program Files\MySQL\MySQL Server 8.0\bin',
    [string]$ShellBin = 'C:\Program Files\MySQL\MySQL Shell 8.0\bin',
    [ValidatePattern('^[A-Za-z0-9.%_:-]+$')][string]$AccountHost = 'localhost',
    [string]$ConfigPath
)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
if (Test-Path -LiteralPath $ConfigPath) { throw "$ConfigPath already exists. Remove it first if you want to start again." }
$admin = (Resolve-Path -LiteralPath $AdminConnection).ProviderPath
foreach ($path in $MySqlBin, $ShellBin) { if (-not (Test-Path -LiteralPath $path)) { throw "$path does not exist" } }
$MySqlBin = (Resolve-Path -LiteralPath $MySqlBin).ProviderPath
$ShellBin = (Resolve-Path -LiteralPath $ShellBin).ProviderPath
if ((Test-Path -LiteralPath $BackupRoot) -and (Get-ChildItem -LiteralPath $BackupRoot -Force | Select-Object -First 1)) { throw "$BackupRoot is not empty" }

$null = New-Item -ItemType Directory -Force -Path $BackupRoot
$root = (Resolve-Path -LiteralPath $BackupRoot).ProviderPath
# Backups contain all data and the password hashes of every account.
Protect-Path $root

$secret = New-Secret
$tools = [pscustomobject]@{ MySqlBin = $MySqlBin; ShellBin = $ShellBin }
# Read access plus what a consistent dump and log copying need. It cannot change any data.
$null = Invoke-Sql $tools $admin @"
CREATE USER IF NOT EXISTS 'backup_agent'@'$AccountHost';
ALTER USER 'backup_agent'@'$AccountHost' IDENTIFIED BY '$secret';
GRANT SELECT, RELOAD, PROCESS, EVENT, TRIGGER, SHOW VIEW, LOCK TABLES, REPLICATION CLIENT, REPLICATION SLAVE, BACKUP_ADMIN, SHOW_ROUTINE
    ON *.* TO 'backup_agent'@'$AccountHost';
"@
$place = @([IO.File]::ReadAllLines($admin) | Where-Object { $_ -match '^\s*(host|port|ssl[-_]\w+)\s*=' })
$connection = Join-Path $root 'source.cnf'
[IO.File]::WriteAllText($connection, "[client]`n$($place -join "`n")`nuser=backup_agent`npassword=$secret`n")
$quote = { param($text) "'" + $text.Replace("'", "''") + "'" }
[IO.File]::WriteAllText($ConfigPath, @"
@{
    SourceConnection  = $(& $quote $connection)
    BackupRoot        = $(& $quote $root)
    MySqlBin          = $(& $quote $MySqlBin)
    ShellBin          = $(& $quote $ShellBin)
    KeepVerified      = 7
    MaxBackupAgeHours = 26
    MaxLogAgeMinutes  = 60
    MinFreeGB         = 5
    Threads           = 4
    SecondCopy        = ''
    AlertWebhook      = ''
    Assertions        = @()
}
"@)
# It may hold the alert address, which is a secret.
Protect-Path $ConfigPath
$null = Import-BackupConfig $ConfigPath
$null = Invoke-Sql $tools $connection 'SELECT 1'
Write-Host "Ready. Settings are in $ConfigPath. Set SecondCopy there, then run Invoke-BackupJob.ps1"
