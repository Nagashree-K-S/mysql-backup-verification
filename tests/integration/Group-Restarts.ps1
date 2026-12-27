# Binary logs that restart on the source, failed backups, retention, and a source that is gone.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
$restored = @()
function Restore([string]$Name, [hashtable]$Options) {
    $server = Restore-ToPoint $config -Directory (Join-Path $folder $Name) @Options 6>$null
    $script:restored += $server
    return $server
}
try {
    New-TestSource
    $second = New-FullBackup $config 6>$null
    $null = Test-FullBackup $config 6>$null

    # The logs restart, and grow past the old numbers, so that every old name exists again with other contents.
    $null = Sql 'CREATE TABLE shop.before_restart (i INT)'
    $null = Copy-BinaryLog $config
    $version = [version](@(Sql 'SELECT VERSION()')[0] -replace '-.*$', '')
    $null = Sql $(if ($version -ge [version]'8.2.0') { 'RESET BINARY LOGS AND GTIDS' } else { 'RESET MASTER' })
    try { $null = Copy-BinaryLog $config } catch { Write-Verbose $_.Exception.Message }
    $null = Sql ((1..20 | ForEach-Object { "CREATE TABLE shop.r$_ (i INT); FLUSH BINARY LOGS;" }) -join ' ')
    $null = Copy-BinaryLog $config
    Test-That 'a restart of the logs is not reported as healthy' (((Get-BackupStatus $config).Problems -join ';') -like '*restarted its binary logs*') ((Get-BackupStatus $config).Problems -join '; ')
    $server = Restore 'restart' @{ Latest = $true }
    $tables = @(Invoke-Sql $tools $server.Connection 'SHOW TABLES FROM shop')
    Test-That 'an old backup is never combined with the new logs' ($tables -contains 'before_restart' -and -not ($tables -match '^r\d+$')) ($tables -join ', ')
    Test-Failure 'a position in the new logs is refused for an old backup' { Restore 'x' @{ StopAtPosition = 'binlog.000015:200' } } 'No backup was finished before'
    $now = @(Sql "SELECT DATE_FORMAT(UTC_TIMESTAMP(), '%Y-%m-%d %H:%i:%s')")[0]
    Test-Failure 'a time after the restart is refused for an old backup' { Restore 'x' @{ StopAt = $now } } 'restarted its logs'
    $check = Test-FullBackup $config -Id $second 6>$null
    Test-That 'a backup from before the restart still passes its check' $check.Passed ($check.Problems -join '; ')

    $null = Sql $(if ($version -ge [version]'8.2.0') { 'RESET BINARY LOGS AND GTIDS' } else { 'RESET MASTER' })
    $third = New-FullBackup $config 6>$null
    Test-That 'a backup right after a restart works and mentions it' (@(@(Get-BackupList $config)[-1].Manifest.warnings -like '*restarted its binary logs*').Count -eq 1)

    # Every backup has failed its check, for a reason that has nothing to do with its data.
    $config.Assertions = @(@{ Name = 'Wrong on purpose'; Sql = 'SELECT 1'; Expected = '2' })
    foreach ($id in $second, $third) { $null = Test-FullBackup $config -Id $id 6>$null }
    $config.Assertions = @()
    Test-Failure 'failed backups are not used by themselves' { Restore 'x' @{ Latest = $true } } 'name it with -BackupId'
    $server = Restore 'named' @{ Latest = $true; BackupId = $third }
    Test-That 'but can be used by name' (@(Invoke-Sql $tools $server.Connection "SHOW TABLES FROM shop LIKE 'r20'").Count -eq 1)

    # Retention
    $check = Test-FullBackup $config 6>$null
    $config.KeepVerified = 1
    Remove-OldBackup $config 6>$null
    Test-That 'logs from before the restart are deleted with their last backup' (@(Get-ChildItem (Join-Path $config.BackupRoot 'binlog') -Directory).Count -eq 1 -and (Get-BackupStatus $config).Healthy) ((Get-BackupStatus $config).Problems -join '; ')

    # The source is gone: the archive must still be of use.
    $null = Sql "CREATE TABLE shop.last_work (i INT)"
    $null = Copy-BinaryLog $config
    Stop-IsolatedServer $tools $source
    $found = @(& (Join-Path $project 'Find-LogEvent.ps1') -Pattern 'shop.last_work' -ConfigPath $configPath 3>$null)
    Test-That 'the archive can be searched while the source is down' ($found.Count -eq 1) ($found | Out-String)
    Push-Location $folder
    try { & (Join-Path $project 'Stop-RestoredServer.ps1') -Directory .\named -ConfigPath $configPath 6>$null } finally { Pop-Location }
    Test-That 'a restored server can be stopped by a relative path' ($server.Process.WaitForExit(30000))
} catch { "FAIL|The restarts group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally {
    foreach ($server in $restored) { Stop-IsolatedServer $tools $server }
    Remove-TestSource
}
