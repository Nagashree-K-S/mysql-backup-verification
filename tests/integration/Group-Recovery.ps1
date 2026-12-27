# Recovery to a point in time, with GTIDs on, as on most replicated servers.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
$restored = @()
function Restore([string]$Name, [hashtable]$Options) {
    $server = Restore-ToPoint $config -Directory (Join-Path $folder $Name) @Options 6>$null
    $script:restored += $server
    return $server
}
function Get-RowCount($Server, [string]$Table) { return [int]@(Invoke-Sql $tools $Server.Connection "SELECT COUNT(*) FROM $Table")[0] }
try {
    New-TestSource "gtid_mode=ON`nenforce_gtid_consistency=ON"
    $early = @(Sql "SELECT DATE_FORMAT(UTC_TIMESTAMP() - INTERVAL 1 HOUR, '%Y-%m-%d %H:%i:%s')")[0]
    $null = New-FullBackup $config 6>$null
    $check = Test-FullBackup $config 6>$null
    Test-That 'a backup of a GTID server passes' $check.Passed ($check.Problems -join '; ')

    # Work after the backup, across several logs, then an accident, then more work.
    foreach ($i in 1..5) { $null = Sql "CALL shop.add_payment(1, $i); FLUSH BINARY LOGS" }
    $null = Sql "INSERT INTO shop.files VALUES (10, RANDOM_BYTES(1024)); UPDATE shop.customers SET note = 'ಬದಲಾದ 🍛' WHERE id = 1"
    $payments = [int]@(Sql 'SELECT COUNT(*) FROM shop.payments')[0]
    $checksum = (Sql 'CHECKSUM TABLE shop.payments, shop.files, shop.customers') -join ','
    Start-Sleep -Milliseconds 1100
    $goodTime = @(Sql "SELECT DATE_FORMAT(UTC_TIMESTAMP(), '%Y-%m-%d %H:%i:%s')")[0]
    Start-Sleep -Milliseconds 1100
    $null = Sql 'DROP TABLE shop.payments'
    $null = Sql "INSERT INTO shop.empty_table VALUES (1)"

    $found = @(& (Join-Path $project 'Find-LogEvent.ps1') -Pattern 'DROP TABLE' -ConfigPath $configPath)
    Test-That 'the accident is found in the logs' ($found.Count -eq 1 -and $found[0].Statement -like '*payments*') ($found | Out-String)
    $rows = @(Find-LogEvent $config -Pattern 'UPDATE `shop`.`customers`' -IncludeRows)
    Test-That 'a row change is found when rows are included' ($rows.Count -eq 1) ($rows | Out-String)
    Test-That 'a search from a later time finds nothing' (@(Find-LogEvent $config -Pattern 'DROP TABLE' -Since '2099-01-01 00:00:00').Count -eq 0)

    $server = Restore 'exact' @{ StopAtPosition = $found[0].StopAtPosition }
    Test-That 'stopping at the position brings the table back' ((Get-RowCount $server 'shop.payments') -eq $payments)
    Test-That 'rows, binary data and text match exactly' (((Invoke-Sql $tools $server.Connection 'CHECKSUM TABLE shop.payments, shop.files, shop.customers') -join ',') -eq $checksum)
    Test-That 'work after the accident is not included' ((Get-RowCount $server 'shop.empty_table') -eq 0)
    $beats = Get-RowCount $server 'shop.heartbeat'; Start-Sleep -Milliseconds 2500
    Test-That 'scheduled events do not run on the restored copy' ((Get-RowCount $server 'shop.heartbeat') -eq $beats)
    Test-That 'the source was not changed' (@(Sql "SHOW TABLES FROM shop LIKE 'payments'").Count -eq 0)

    $server = Restore 'time' @{ StopAt = $goodTime }
    Test-That 'stopping at a UTC time brings the table back' (((Invoke-Sql $tools $server.Connection 'CHECKSUM TABLE shop.payments, shop.files, shop.customers') -join ',') -eq $checksum)
    $server = Restore 'latest' @{ Latest = $true }
    Test-That '-Latest includes the accident and the work after it' ((Get-RowCount $server 'shop.empty_table') -eq 1)

    # Points that cannot be reached
    Test-Failure 'a time before the first backup is refused' { Restore-ToPoint $config -Directory (Join-Path $folder 'x') -StopAt $early } 'No backup was finished before'
    Test-Failure 'a time beyond the archive is refused' { Restore-ToPoint $config -Directory (Join-Path $folder 'x') -StopAt '2099-01-01 00:00:00' } 'only reach'
    Test-Failure 'an unclear time is refused' { Restore-ToPoint $config -Directory (Join-Path $folder 'x') -StopAt '23/12/2026 10:00' } 'is not a UTC time'
    Test-Failure 'two targets at once are refused' { Restore-ToPoint $config -Directory (Join-Path $folder 'x') -Latest -StopAt $goodTime } 'exactly one'
    Test-Failure 'an existing folder is never overwritten' { Restore-ToPoint $config -Directory (Join-Path $folder 'exact') -Latest } 'already exists'
    $archive = (Get-ChildItem (Join-Path $config.BackupRoot 'binlog') -Directory)[0].FullName
    $logs = @(Get-ChildItem $archive -File | Where-Object Name -Match '\.\d{6}$' | Sort-Object Name)
    Move-Item $logs[-3].FullName (Join-Path $folder 'hidden')
    Test-Failure 'a missing log is noticed instead of skipped' { Restore-ToPoint $config -Directory (Join-Path $folder 'x') -Latest } "$($logs[-3].Name) is missing"
    Test-That 'a refused restore leaves no folder' (-not (Test-Path (Join-Path $folder 'x')))
    Move-Item (Join-Path $folder 'hidden') $logs[-3].FullName

    & (Join-Path $project 'Stop-RestoredServer.ps1') -Directory (Join-Path $folder 'latest') -ConfigPath $configPath 6>$null
    Test-That 'a restored server can be stopped' ($restored[-1].Process.WaitForExit(30000))
    Test-Failure 'the stop script refuses any other server' { & (Join-Path $project 'Stop-RestoredServer.ps1') -Directory $source.Directory -ConfigPath $configPath } 'is not a restored server'
} catch { "FAIL|The recovery group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally {
    foreach ($server in $restored) { Stop-IsolatedServer $tools $server }
    Remove-TestSource
}
