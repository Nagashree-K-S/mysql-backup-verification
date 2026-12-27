# Things that go wrong. Each one must be noticed, and must not harm older backups.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
try {
    New-TestSource
    $config.KeepVerified = 1
    $null = New-FullBackup $config 6>$null
    $first = Test-FullBackup $config 6>$null
    Test-That 'the first backup passes' $first.Passed ($first.Problems -join '; ')
    Test-That 'the status is healthy' ((Get-BackupStatus $config).Healthy) ((Get-BackupStatus $config).Problems -join '; ')

    # Backups that must not be created
    $config.MinFreeGB = 1000000
    Test-Failure 'too little disk space stops the backup before it starts' { New-FullBackup $config } 'Not enough disk space'
    $config.MinFreeGB = 1
    $good = $config.SourceConnection
    $config.SourceConnection = Join-Path $folder 'wrong.cnf'
    Set-Content -LiteralPath $config.SourceConnection ((Get-Content $good) -replace '^password=.*$', 'password=wrong-Secret-9')
    Test-Failure 'a wrong password stops the backup' { New-FullBackup $config } 'Access denied'
    $config.SourceConnection = $good
    Test-That 'the wrong password is not in the log' (-not (Get-ChildItem (Join-Path $config.BackupRoot 'log') | Select-String -SimpleMatch 'wrong-Secret-9' -Quiet))
    $lock = Enter-BackupLock $config 'backup'
    Test-Failure 'two backups cannot run at once' { New-FullBackup $config } 'already running'
    $lock.Dispose()
    Test-That 'failed attempts leave no folder' (@(Get-ChildItem (Join-Path $config.BackupRoot 'full') -Directory).Count -eq 1)

    # A power cut during a backup leaves a .partial folder.
    $null = New-Item -ItemType Directory (Join-Path $config.BackupRoot 'full/20200101T000000Z.partial/dump')
    Test-That 'an interrupted backup is not listed' (@(Get-BackupList $config).Count -eq 1)

    # Damage. The newest backup fails, the older good one must survive.
    Start-Sleep -Seconds 1
    $second = New-FullBackup $config 6>$null
    $path = Join-Path $config.BackupRoot "full/$second"
    Test-That 'an unchecked backup is reported' (@((Get-BackupStatus $config).Problems -like '*has not been verified').Count -eq 1)
    $data = @(Get-ChildItem "$path/dump" -Filter '*orders*.zst')[0].FullName
    $bytes = [IO.File]::ReadAllBytes($data); $keep = $bytes.Clone()
    $bytes[[int]($bytes.Length / 2)] = $bytes[[int]($bytes.Length / 2)] -bxor 1
    [IO.File]::WriteAllBytes($data, $bytes)
    $check = Test-FullBackup $config 6>$null
    Test-That 'one changed bit fails the check' (-not $check.Passed -and $check.Problems[0] -like '*damaged*') ($check.Problems -join '; ')
    Remove-OldBackup $config 6>$null
    Test-That 'a failed backup never replaces the last good one' (@(Get-BackupList $config | Where-Object Verified).Id -eq $first.Id)
    Test-That 'an interrupted backup is cleaned up' (-not (Test-Path (Join-Path $config.BackupRoot 'full/20200101T000000Z.partial')))
    $status = Write-BackupReport $config
    Test-That 'the report shows the failure' (-not $status.Healthy -and (Get-Content -Raw (Join-Path $config.BackupRoot 'report.html')) -like '*is damaged*')
    Remove-Item -LiteralPath $data
    Test-That 'a missing file fails the check' (((Test-FullBackup $config 6>$null).Problems -join '; ') -like '*is missing*')
    [IO.File]::WriteAllBytes($data, $keep)

    # The dump is intact, but does not hold what the source had.
    $manifestPath = Join-Path $path 'manifest.json'
    $manifest = Get-Content -Raw -Encoding UTF8 $manifestPath
    $changed = $manifest | ConvertFrom-Json
    ($changed.tables | Where-Object name -Like '*orders*').checksum = '12345'
    ($changed.tables | Where-Object name -Like '*no_key*').rows = 4
    $changed.objects = @($changed.objects | Where-Object { $_ -notlike 'view shop.totals*' }) + 'trigger shop.lost abc'
    [IO.File]::WriteAllText($manifestPath, ($changed | ConvertTo-Json -Depth 8))
    $check = Test-FullBackup $config 6>$null
    $text = $check.Problems -join '; '
    Test-That 'different contents, row counts and objects are all found' (-not $check.Passed -and $text -like '*orders* different contents*' -and $text -like '*no_key* has 3 rows instead of 4*' -and $text -like '*shop.lost*' -and $text -like '*Unexpected: view shop.totals*') $text
    [IO.File]::WriteAllText($manifestPath, $manifest)

    # Retention, once the newer backup is good
    $check = Test-FullBackup $config 6>$null
    Test-That 'the repaired backup passes' $check.Passed ($check.Problems -join '; ')
    Remove-OldBackup $config 6>$null
    Test-That 'the older backup is now deleted' ((@(Get-BackupList $config).Id -join ',') -eq $second) (@(Get-BackupList $config).Id -join ',')
    $start = @(Get-BackupList $config)[0].Manifest.startLog.file
    $archive = (Get-ChildItem (Join-Path $config.BackupRoot 'binlog') -Directory)[0].FullName
    $oldest = @(Get-ChildItem $archive -File | Where-Object Name -Match '\.\d{6}$' | Sort-Object Name)[0].Name
    Test-That 'only logs that no backup needs are deleted' ($oldest -eq $start) "$oldest, needed $start"

    # Old age
    $config.MaxBackupAgeHours = 0; $config.MaxLogAgeMinutes = 0; Start-Sleep -Seconds 1
    $problems = (Get-BackupStatus $config).Problems -join '; '
    Test-That 'a job that stopped running is noticed' ($problems -like '*older than*' -and $problems -like '*last copied*') $problems
} catch { "FAIL|The failures group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally { Remove-TestSource }
