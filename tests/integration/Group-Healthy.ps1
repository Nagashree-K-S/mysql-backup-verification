# A good backup, taken while the source is busy.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
try {
    New-TestSource
    Test-Failure 'a check without any backup is an error' { Test-FullBackup $config } 'no finished backup'
    Test-That 'no backup at all is reported' ((Get-BackupStatus $config).Problems -contains 'There is no verified backup')

    # Grants that point at a dropped database normally stop MySQL Shell.
    $null = Sql "CREATE DATABASE gone; CREATE PROCEDURE gone.p() SELECT 1; GRANT EXECUTE ON PROCEDURE gone.p TO shop_reader; DROP DATABASE gone"
    $null = Sql 'CREATE TABLE shop.old_engine (id INT) ENGINE = MyISAM'
    $busy = Start-Job -ArgumentList $project, $tools, $source.Connection -ScriptBlock {
        param($project, $tools, $connection)
        Import-Module (Join-Path $project 'src/BackupTools/BackupTools.psd1')
        Invoke-Sql $tools $connection ("INSERT INTO shop.payments (customer_id, amount) VALUES (1, 1); UPDATE shop.customers SET note = UUID() WHERE id = 1; DO SLEEP(0.005);`n" * 20000)
    }
    $deadline = (Get-Date).AddSeconds(30)
    while ([int]@(Sql 'SELECT COUNT(*) FROM shop.payments')[0] -lt 20) { if ((Get-Date) -gt $deadline) { throw 'The writer did not start' }; Start-Sleep -Milliseconds 200 }
    $id = New-FullBackup $config 6>$null
    $rowsAfter = [int]@(Sql 'SELECT COUNT(*) FROM shop.payments')[0]
    $backup = @(Get-BackupList $config)[-1]
    $rowsBackedUp = [int]($backup.Manifest.tables | Where-Object name -Like '*payments*').rows
    Test-That 'the source kept writing during the backup' ($rowsAfter -gt $rowsBackedUp -and $rowsBackedUp -gt 20) "$rowsBackedUp then $rowsAfter"
    Test-That 'the logs moved between the dump and the checkpoint' ($backup.Manifest.startLog.position -ne $backup.Manifest.checkpoint.position)
    # Disconnecting the writer ends it at once. Stop-Job alone would wait for all its statements.
    $null = Sql ((Sql "SELECT CONCAT('KILL ', id, ';') FROM information_schema.processlist WHERE user = 'dba' AND id <> CONNECTION_ID()") -join ' ')
    $null = Wait-Job $busy -Timeout 30; Remove-Job $busy -Force

    $check = Test-FullBackup $config -Id $id 6>$null
    Test-That 'the restored copy matches the source at the checkpoint' $check.Passed ($check.Problems -join '; ')
    Test-That 'every table was compared' (@($backup.Manifest.tables).Count -eq [int]@(Sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema IN ('shop', 'odd names')")[0]) "$(@($backup.Manifest.tables).Count) tables"
    foreach ($kind in 'view shop.totals', 'procedure shop.add_payment', 'function shop.double_it', 'trigger shop.payments_check', 'event shop.beat', 'foreign key shop.payments', 'account reader@%', 'account root@localhost', 'index shop.customers.customers_expression') {
        Test-That "the inventory has $kind" (@($backup.Manifest.objects -like "$kind*").Count -ge 1)
    }
    Test-That 'a stale grant is a warning, not a failure' (@($backup.Manifest.warnings -like '*no longer exist*').Count -eq 1) ($backup.Manifest.warnings -join '; ')
    Test-That 'a MyISAM table is a warning' (@($backup.Manifest.warnings -like '*old_engine*').Count -eq 1) ($backup.Manifest.warnings -join '; ')
    Test-That 'a FLOAT column is a warning that names it' (@($backup.Manifest.warnings -like '*numbers*FLOAT values (f)*').Count -eq 1) ($backup.Manifest.warnings -join '; ')
    Test-That 'the temporary server is removed' (@(Get-ChildItem (Join-Path $config.BackupRoot 'work') -Filter 'verify-*').Count -eq 0)

    $config.Assertions = @(@{ Name = 'No bad payments'; Sql = 'SELECT COUNT(*) FROM shop.payments WHERE amount <= 0'; Expected = '0' }, @{ Name = 'Wrong on purpose'; Sql = 'SELECT 1'; Expected = '2' })
    $check = Test-FullBackup $config 6>$null
    Test-That 'a failed assertion fails the check, and names itself' (-not $check.Passed -and @($check.Problems).Count -eq 1 -and $check.Problems[0] -like 'Wrong on purpose*') ($check.Problems -join '; ')
    $config.Assertions = @()

    # Rights and secrets
    $agent = $config.SourceConnection
    Test-Failure 'the backup account cannot change data' { Invoke-Sql $tools $agent 'DELETE FROM shop.payments' } 'denied'
    Test-Failure 'the backup account cannot create accounts' { Invoke-Sql $tools $agent "CREATE USER x" } 'denied'
    $secret = ((Get-Content $agent) -match '^password=')[0].Substring(9)
    $leaks = @(Get-ChildItem $config.BackupRoot -Recurse -File | Where-Object { $_.FullName -ne $agent -and $_.Length -lt 20MB } | Select-String -SimpleMatch $secret -List)
    Test-That 'the password is in no log, report or backup file' ($secret.Length -gt 20 -and $leaks.Count -eq 0) ($leaks.Path -join ', ')
    $others = @((Get-Acl -LiteralPath $config.BackupRoot).Access | Where-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -in 'S-1-1-0', 'S-1-5-11', 'S-1-5-32-545' })
    Test-That 'other Windows users cannot read the backups' ($others.Count -eq 0)

    # The whole job, as the scheduler runs it
    $text = (Get-Content -Raw $configPath) -replace 'MinFreeGB\s+= 5', 'MinFreeGB = 1'
    Set-Content -LiteralPath $configPath $text
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $project 'Invoke-BackupJob.ps1') -ConfigPath $configPath
    Test-That 'the scheduled job succeeds with exit code 0' ($LASTEXITCODE -eq 0) "exit code $LASTEXITCODE"
    $report = Get-Content -Raw -Encoding UTF8 (Join-Path $config.BackupRoot 'report.html')
    Test-That 'the report says healthy' ($report -like '*<strong>Healthy.</strong>*')
    $plan = & (Join-Path $project 'Register-BackupTasks.ps1') -ConfigPath $configPath -WhatIf 6>&1 | Out-String
    Test-That 'registering tasks with -WhatIf creates nothing' (-not (Get-ScheduledTask -TaskName 'MySQL backup' -ErrorAction SilentlyContinue)) $plan
} catch { "FAIL|The healthy group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally { Remove-TestSource }
