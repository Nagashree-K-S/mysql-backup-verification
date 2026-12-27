# Source servers and schemas that are valid but not standard.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
$restored = $null
try {
    $settings = "partial_revokes=ON`ninnodb_page_size=32768`nloose-mysql_native_password=ON"
    # Encrypted logs need a key store. MySQL 8.4 no longer has this simple one, so they are tested on 8.0 only.
    $encrypted = Test-Path (Join-Path (Split-Path $MySqlBin) 'lib/plugin/keyring_file.dll')
    if ($encrypted) { $settings += "`nearly-plugin-load=keyring_file.dll`nkeyring_file_data=$($folder.Replace('\', '/'))/keyring`nbinlog_encryption=ON" }
    New-TestSource $settings
    $null = Sql @'
CREATE USER partial@localhost; GRANT SELECT ON *.* TO partial@localhost; REVOKE SELECT ON mysql.* FROM partial@localhost;
CREATE USER old_login@localhost IDENTIFIED WITH mysql_native_password BY 'sample-Password-3';
GRANT SELECT (id), UPDATE (note) ON shop.customers TO old_login@localhost; GRANT EXECUTE ON PROCEDURE shop.add_payment TO old_login@localhost;
CREATE TABLE shop.`back\slash` (`col\umn` FLOAT, i INT PRIMARY KEY DEFAULT 7); INSERT INTO shop.`back\slash` VALUES (1.5, 1);
CREATE TABLE shop.no_key_float (f FLOAT, n INT);
CREATE USER gone@localhost; CREATE DEFINER = gone@localhost VIEW shop.no_definer AS SELECT id FROM shop.customers; DROP USER gone@localhost;
CREATE TABLE shop.gone (i INT); CREATE VIEW shop.broken AS SELECT i FROM shop.gone; CREATE VIEW shop.broken_too AS SELECT i FROM shop.broken; DROP TABLE shop.gone;
CREATE TABLE shop.narrow (i INT, j INT); CREATE VIEW shop.broken_column AS SELECT j FROM shop.narrow; ALTER TABLE shop.narrow DROP j;
CREATE EVENT shop.once ON SCHEDULE AT NOW() + INTERVAL 2 SECOND DO SELECT 1;
'@
    if ($encrypted) { Test-That 'the source encrypts its logs' ((Sql 'SHOW BINARY LOGS')[-1] -like '*Yes') }

    # A login saved by mysql_config_editor. Port 1 has no server, so using it would fail.
    $env:MYSQL_TEST_LOGIN_FILE = Join-Path $folder 'login.cnf'
    $null = & (Join-Path $MySqlBin 'mysql_config_editor.exe') set --host=127.0.0.1 --port=1 --user=somebody --skip-warn
    Test-That 'a saved login exists for this test' (Test-Path $env:MYSQL_TEST_LOGIN_FILE)
    Test-That 'a saved login cannot send commands to another server' (@(Sql 'SELECT @@port')[0] -eq $source.Port)

    $null = New-FullBackup $config 6>$null
    Start-Sleep -Seconds 2
    $check = Test-FullBackup $config 6>$null
    Test-That 'the backup passes' $check.Passed ($check.Problems -join '; ')
    $backup = @(Get-BackupList $config)[-1]
    $warnings = $backup.Manifest.warnings -join '; '
    Test-That 'broken views are named in a warning' ($warnings -like '*shop.broken,*' -and $warnings -like '*shop.broken_too*' -and $warnings -like '*shop.broken_column*') $warnings
    Test-That 'and their text is kept' ((Get-Content -Raw (Join-Path $backup.Path 'broken-views.sql')).Contains('CREATE VIEW `shop`.`broken` AS select')) (Get-Content -Raw (Join-Path $backup.Path 'broken-views.sql'))
    Test-That 'a view that only lacks its definer is restored' (@($backup.Manifest.objects -like 'view shop.no_definer *').Count -eq 1 -and $warnings -notlike '*no_definer*') $warnings
    Test-That 'FLOAT without a primary key is a warning' (@($backup.Manifest.warnings -like '*no primary key*').Count -eq 1 -and @($backup.Manifest.warnings -like '*no_key_float*no primary key*').Count -eq 1) $warnings

    # The comparison must see a lost grant, a lost password and a changed default.
    $null = Sql "CREATE TABLE shop.later (i INT); INSERT INTO shop.later VALUES (1); GRANT INSERT ON shop.later TO old_login@localhost"
    $null = Copy-BinaryLog $config
    $restored = Restore-ToPoint $config -Directory (Join-Path $folder 'restored') -Latest 6>$null
    Test-That 'changes after the backup are replayed' (@(Invoke-Sql $tools $restored.Connection 'SELECT i FROM shop.later')[0] -eq '1')
    $module = Get-Module BackupTools
    $before = & $module { param($c, $s) Get-Inventory $c $s } $tools $restored.Connection
    foreach ($case in @('grant', 'REVOKE SELECT ON shop.* FROM shop_reader'), @('role', "REVOKE shop_reader FROM 'reader'@'%'"), @('password', "ALTER USER 'reader'@'%' IDENTIFIED BY 'sample-Password-4'"), @('column default', 'ALTER TABLE shop.orders ALTER amount SET DEFAULT 5')) {
        $null = Invoke-Sql $tools $restored.Connection $case[1]
        $after = & $module { param($c, $s) Get-Inventory $c $s } $tools $restored.Connection
        Test-That "a changed $($case[0]) is noticed" (@(Compare-Object $before $after).Count -ge 1)
        $before = $after
    }

    # A manifest written by the first version has no columns, grants or new settings.
    $path = Join-Path $backup.Path 'manifest.json'
    $old = Get-Content -Raw -Encoding UTF8 $path | ConvertFrom-Json
    $new = & $module { param($m, $o) Compare-Fingerprint $m ([pscustomobject]@{ tables = $m.tables; objects = $o }) } ([pscustomobject]@{ format = 1; tables = $old.tables; objects = @($old.objects -notmatch '^(columns|grants) ') }) $old.objects
    Test-That 'a backup made by the first version can still be compared' (@($new).Count -eq 0) ($new -join '; ')

    # The log file is in use by the other scheduled task.
    $log = [IO.File]::Open((Join-Path $config.BackupRoot "log/$([DateTime]::UtcNow.ToString('yyyy-MM')).log"), 'Open', 'ReadWrite', 'None')
    try { Write-BackupLog $config 'test' 3>$null 6>$null; Test-That 'a busy log file does not stop a job' $true }
    catch { Test-That 'a busy log file does not stop a job' $false $_.Exception.Message } finally { $log.Dispose() }

    $share = '\\localhost\' + $folder.Substring(0, 1) + '$' + $folder.Substring(2)
    if (Test-Path -LiteralPath $share) { Test-That 'free space on a network share can be read' ((& $module { param($p) Get-FreeSpace $p } $share) -gt 0) }
    $text = Get-Content -Raw $configPath
    foreach ($bad in 'Threads           = 0', "Threads           = 'many'") {
        $file = Join-Path $folder 'bad.psd1'
        Set-Content -LiteralPath $file ($text -replace 'Threads\s+= 4', $bad)
        Test-Failure "the setting '$($bad -replace '\s+', ' ')' is refused" { Import-BackupConfig $file } 'Threads must be a number'
    }

    # A new server without any database of its own
    $null = Sql 'DROP DATABASE shop; DROP DATABASE `odd names`'
    $null = New-FullBackup $config 6>$null
    $check = Test-FullBackup $config 6>$null
    Test-That 'a server without databases passes' $check.Passed ($check.Problems -join '; ')
} catch { "FAIL|The unusual group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally {
    if ($restored) { Stop-IsolatedServer $tools $restored }
    Remove-TestSource
}
