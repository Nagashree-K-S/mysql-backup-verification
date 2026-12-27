# Second copy, alerts and monitoring.
param([string]$MySqlBin, [string]$ShellBin)
. (Join-Path $PSScriptRoot 'Common.ps1') $MySqlBin $ShellBin
$restored = $null; $listener = $null
try {
    New-TestSource
    $second = Join-Path $folder 'second'
    $inbox = Join-Path $folder 'inbox.txt'
    $port = & (Get-Module BackupTools) { Get-FreePort }
    # Receives the alerts and keeps them in a file.
    $listener = Start-Job -ArgumentList $port, $inbox -ScriptBlock {
        param($port, $inbox)
        $server = New-Object Net.HttpListener
        $server.Prefixes.Add("http://localhost:$port/")
        $server.Start()
        Set-Content -LiteralPath $inbox -Value 'ready'
        while ($true) {
            $context = $server.GetContext()
            $reader = New-Object IO.StreamReader($context.Request.InputStream, [Text.Encoding]::UTF8)
            Add-Content -LiteralPath $inbox -Value ($reader.ReadToEnd() | ConvertFrom-Json).text.Replace("`n", ' ')
            $context.Response.Close()
        }
    }
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path $inbox)) { if ((Get-Date) -gt $deadline) { throw 'The alert receiver did not start' }; Start-Sleep -Milliseconds 200 }
    function Get-Alert { return @(Get-Content -LiteralPath $inbox | Select-Object -Skip 1) }
    function Invoke-Script([string]$Name, [string[]]$More = @()) {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $project $Name) -ConfigPath $configPath @More
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $output -join "`n" }
    }
    $text = (Get-Content -Raw $configPath) -replace 'MinFreeGB\s+= 5', 'MinFreeGB = 1' -replace "SecondCopy\s+= ''", "SecondCopy = '$second'" -replace "AlertWebhook\s+= ''", "AlertWebhook = 'http://localhost:$port/secret-path'"
    Set-Content -LiteralPath $configPath $text
    $config = Import-BackupConfig $configPath

    $run = Invoke-Script 'Get-BackupHealth.ps1'
    Test-That 'health is exit code 1 without a backup' ($run.Code -eq 1 -and $run.Text -like 'ATTENTION: There is no verified backup*') $run.Text
    $run = Invoke-Script 'Invoke-BackupJob.ps1'
    Test-That 'the job with a second copy succeeds' ($run.Code -eq 0) $run.Text
    $status = Get-Content -Raw (Join-Path $config.BackupRoot 'status.json') | ConvertFrom-Json
    Test-That 'status.json says healthy' ($status.healthy -and $status.newestVerified.id) ($status | Out-String)
    $run = Invoke-Script 'Get-BackupHealth.ps1' '-Json'
    Test-That 'health is exit code 0 afterwards' ($run.Code -eq 0 -and ($run.Text | ConvertFrom-Json).healthy) $run.Text
    Test-That 'a healthy job sends nothing' (@(Get-Alert).Count -eq 0) ((Get-Alert) -join '; ')
    Test-That 'the second copy does not hold the password' (-not (Get-ChildItem $second -Recurse -Filter '*.cnf'))

    # Problems are sent once, and so is their end.
    $away = "$second-away"
    Move-Item $second $away
    Set-Content -LiteralPath $second 'not a folder'
    $run = Invoke-Script 'Copy-BinaryLogs.ps1'
    $null = Invoke-Script 'Copy-BinaryLogs.ps1'
    Test-That 'a lost second copy is an error and one alert' ($run.Code -eq 1 -and @(Get-Alert).Count -eq 1 -and @(Get-Alert)[0] -like '*needs attention*second copy*') ((Get-Alert) -join '; ')
    Remove-Item -LiteralPath $second; Move-Item $away $second
    $run = Invoke-Script 'Copy-BinaryLogs.ps1'
    Test-That 'and its return is another' ($run.Code -eq 0 -and @(Get-Alert).Count -eq 2 -and @(Get-Alert)[1] -like '*healthy again*') ((Get-Alert) -join '; ')
    Stop-Job $listener
    Send-BackupAlert $config -Name 'test' -Problems 'x' 6>$null
    $log = Get-ChildItem (Join-Path $config.BackupRoot 'log') | Get-Content -Raw
    Test-That 'an alert that cannot be sent is logged without its address' ($log -like '*alert could not be sent*' -and $log -notlike '*secret-path*')

    # The logs restart. The second copy must follow, and keep the old logs with the old backup.
    $old = @(Get-BackupList $config)[-1].Id
    $null = Sql 'CREATE TABLE shop.before_restart (i INT)'
    $null = Copy-BinaryLog $config; Sync-SecondCopy $config -LogsOnly
    $null = Sql $(if (([version](@(Sql 'SELECT VERSION()')[0] -replace '-.*$', '')) -ge [version]'8.2.0') { 'RESET BINARY LOGS AND GTIDS' } else { 'RESET MASTER' })
    $null = Sql 'CREATE TABLE shop.after_restart (i INT)'
    $new = New-FullBackup $config 6>$null
    $check = Test-FullBackup $config 6>$null
    Sync-SecondCopy $config 6>$null
    Test-That 'both series of logs are in the second copy' ($check.Passed -and @(Get-ChildItem (Join-Path $second 'binlog') -Directory).Count -eq 2 -and (Get-BackupStatus $config).Healthy) ((Get-BackupStatus $config).Problems -join '; ')
    $null = Sql 'CREATE TABLE shop.latest (i INT)'
    $null = Copy-BinaryLog $config; Sync-SecondCopy $config -LogsOnly

    # The computer is lost: only the second copy is left, without the login of the source.
    Stop-IsolatedServer $tools $source
    Rename-Item -LiteralPath $config.BackupRoot 'lost'
    $rescue = Join-Path $folder 'rescue.psd1'
    Set-Content -LiteralPath $rescue "@{ SourceConnection = 'C:\not\there.cnf'; BackupRoot = '$second'; MySqlBin = '$MySqlBin'; ShellBin = '$ShellBin'; MinFreeGB = 1 }"
    $rescued = Import-BackupConfig $rescue
    $restored = Restore-ToPoint $rescued -Directory (Join-Path $folder 'rescued') -Latest 6>$null
    Test-That 'the second copy alone restores everything up to the last log' (@(Invoke-Sql $tools $restored.Connection "SHOW TABLES FROM shop LIKE 'latest'").Count -eq 1)
    $check = Test-FullBackup $rescued -Id $old 6>$null
    Test-That 'and its older backup still passes with the older logs' $check.Passed ($check.Problems -join '; ')

    $rescued.KeepVerified = 1
    Remove-OldBackup $rescued 6>$null
    Test-That 'retention works on the second copy' ((@(Get-BackupList $rescued).Id -join ',') -eq $new) (@(Get-BackupList $rescued).Id -join ',')
} catch { "FAIL|The operations group stopped: $($_.Exception.Message) $($_.ScriptStackTrace)" } finally {
    if ($listener) { Remove-Job $listener -Force }
    if ($restored) { Stop-IsolatedServer $tools $restored }
    Remove-TestSource
}
