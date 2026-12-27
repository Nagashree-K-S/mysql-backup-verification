# Binary logs that are lost or restarted on the source, and a source that is down.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
try {
    New-TestSource
    $null = New-FullBackup $config 6>$null
    $archive = (Get-ChildItem (Join-Path $config.BackupRoot 'binlog') -Directory)[0].FullName
    $null = Sql 'SET GLOBAL event_scheduler = OFF'
    $null = Copy-BinaryLog $config
    $files = @(Get-ChildItem $archive -File).Count
    $null = Copy-BinaryLog $config; $null = Copy-BinaryLog $config
    Test-That 'an idle server does not collect empty logs' (@(Get-ChildItem $archive -File).Count -eq $files)
    $null = New-FullBackup $config 6>$null
    $check = Test-FullBackup $config 6>$null
    Test-That 'a backup of an idle server passes' $check.Passed ($check.Problems -join '; ')
    $null = Sql "CREATE TABLE shop.a (i INT); FLUSH BINARY LOGS; CREATE TABLE shop.b (i INT); FLUSH BINARY LOGS"
    $last = @(Sql 'SHOW BINARY LOGS')[-1].Split("`t")[0]
    $null = Sql "PURGE BINARY LOGS TO '$last'"
    Test-Failure 'logs deleted before copying are noticed' { Copy-BinaryLog $config } 'deleted binary logs before'
    $version = [version](@(Sql 'SELECT VERSION()')[0] -replace '-.*$', '')
    $null = Sql $(if ($version -ge [version]'8.2.0') { 'RESET BINARY LOGS AND GTIDS' } else { 'RESET MASTER' })
    Test-Failure 'a restart of the logs is noticed' { Copy-BinaryLog $config } 'restarted its binary logs'
    Test-That 'the old log archive is kept' (@(Get-ChildItem (Join-Path $config.BackupRoot 'binlog') -Directory -Filter '*-reset-*').Count -eq 1)
    Test-That 'a new full backup works after that' ([bool](New-FullBackup $config 6>$null))
    $check = Test-FullBackup $config 6>$null
    Test-That 'and passes verification' $check.Passed ($check.Problems -join '; ')

    # The job must tell the scheduler when it fails.
    Stop-IsolatedServer $tools $source
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $project 'Invoke-BackupJob.ps1') -ConfigPath $configPath 2>$null
    Test-That 'the job returns exit code 1 when the source is down' ($LASTEXITCODE -eq 1) "exit code $LASTEXITCODE"
} catch { "FAIL|The logs group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally { Remove-TestSource }
