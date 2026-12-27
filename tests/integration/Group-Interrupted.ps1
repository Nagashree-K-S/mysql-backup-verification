# Jobs that were killed, positions that do not exist, and logs with gaps.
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
    # A check that was killed: its server still runs and its files are still there.
    $work = Join-Path $config.BackupRoot 'work/verify-20200101T000000Z-abcdef'
    $orphan = Start-IsolatedServer $tools $work
    $null = New-Item -ItemType Directory (Join-Path $config.BackupRoot 'full/20200101T000000Z.partial/dump')
    $null = New-FullBackup $config 6>$null
    Test-That 'the server of a killed check is stopped' $orphan.Process.HasExited
    Test-That 'files of killed jobs are removed before old backups are' (-not (Test-Path $work) -and -not (Test-Path (Join-Path $config.BackupRoot 'full/20200101T000000Z.partial')))
    $check = Test-FullBackup $config 6>$null
    Test-That 'the first backup passes' $check.Passed ($check.Problems -join '; ')

    # Positions that do not exist
    $end = @(Get-BackupList $config)[0].Manifest.checkpoint; $log = $end.file
    Test-Failure 'a position beyond the end of a log is refused' { Restore 'x' @{ StopAtPosition = "${log}:99999999" } } 'has no position'
    Test-Failure 'a log with another name is refused' { Restore 'x' @{ StopAtPosition = $log.Replace('binlog', 'other') + ":$($end.position)" } } 'is not one of the archived logs'
    Test-Failure 'an unknown backup is refused' { Restore 'x' @{ Latest = $true; BackupId = '20200101T000000Z' } } 'no finished backup named'

    # A gap in the logs
    $null = Sql 'CREATE TABLE shop.before_gap (i INT)'
    $null = Copy-BinaryLog $config
    $null = Sql 'CREATE TABLE shop.a (i INT); FLUSH BINARY LOGS; CREATE TABLE shop.b (i INT); FLUSH BINARY LOGS'
    $null = Sql "PURGE BINARY LOGS TO '$(@(Sql 'SHOW BINARY LOGS')[-1].Split("`t")[0])'"
    try { $null = Copy-BinaryLog $config } catch { Write-Verbose $_.Exception.Message }
    $status = Get-BackupStatus $config
    Test-That 'a gap in the logs is not reported as healthy' (-not $status.Healthy -and -not $status.RecoverableToUtc -and ($status.Problems -join ';') -like '*missing from the archive*') ($status.Problems -join '; ')
    $reason = try { $null = Restore 'x' @{ Latest = $true } } catch { $_.Exception.Message }
    Test-That 'the error gives the last position before the gap' ($reason -match 'can be reached is (\S+:\d+)\.') $reason
    $server = Restore 'gap' @{ StopAtPosition = $Matches[1] }
    Test-That 'and that position can be restored' (@(Invoke-Sql $tools $server.Connection "SHOW TABLES FROM shop LIKE 'before_gap'").Count -eq 1)
    $null = Sql 'FLUSH BINARY LOGS; FLUSH BINARY LOGS'
    $null = Sql "PURGE BINARY LOGS TO '$(@(Sql 'SHOW BINARY LOGS')[-1].Split("`t")[0])'"
    $null = New-FullBackup $config 6>$null
    Test-That 'a backup right after a gap works and mentions it' (@(@(Get-BackupList $config)[-1].Manifest.warnings -like '*deleted binary logs*').Count -eq 1)
    $check = Test-FullBackup $config 6>$null
    Test-That 'and passes' ($check.Passed -and (Get-BackupStatus $config).Healthy) (($check.Problems + (Get-BackupStatus $config).Problems) -join '; ')
} catch { "FAIL|The interrupted group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally {
    foreach ($server in $restored) { Stop-IsolatedServer $tools $server }
    if ($orphan) { Stop-IsolatedServer $tools $orphan }
    Remove-TestSource
}
