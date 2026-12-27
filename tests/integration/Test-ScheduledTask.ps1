<#
.SYNOPSIS
  Registers the real scheduled tasks, checks them and removes them. Meant for CI: it needs
  administrator rights and refuses to run where the tasks already exist.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
if (Get-ScheduledTask -TaskName 'MySQL backup', 'MySQL binary logs' -ErrorAction SilentlyContinue) { throw 'The tasks already exist on this computer, so this test would replace them.' }
$folder = Join-Path ([IO.Path]::GetTempPath()) "mbv $([guid]::NewGuid().ToString('N').Substring(0, 8))"
$null = New-Item -ItemType Directory -Path (Join-Path $folder 'backups')
$config = Join-Path $folder 'config.psd1'
Set-Content -LiteralPath $config "@{ SourceConnection = 'none.cnf'; BackupRoot = '$folder\backups'; MySqlBin = '$folder'; ShellBin = '$folder' }"
$register = Join-Path $project 'Register-BackupTasks.ps1'
try {
    & $register -ConfigPath $config -WhenLoggedOff
    foreach ($name in 'MySQL backup', 'MySQL binary logs') {
        $task = Get-ScheduledTask -TaskName $name
        if ("$($task.Principal.LogonType)" -ne 'S4U') { throw "$name does not run while logged off" }
        if ($task.Settings.DisallowStartIfOnBatteries -or $task.Settings.StopIfGoingOnBatteries) { throw "$name does not run on battery" }
    }
    # MySQL is not there, so the job must fail, which proves that Windows can start it with these arguments.
    Start-ScheduledTask -TaskName 'MySQL binary logs'
    $log = Join-Path $folder 'backups/log'
    $deadline = (Get-Date).AddSeconds(90)
    while (-not (Get-ChildItem $log -File -ErrorAction SilentlyContinue)) { if ((Get-Date) -gt $deadline) { throw 'The task did not run' }; Start-Sleep -Seconds 1 }
    if (-not (Get-ChildItem $log | Select-String -SimpleMatch 'mysql.exe was not found' -Quiet)) { throw "Unexpected log: $(Get-ChildItem $log | Get-Content -Raw)" }
} finally { & $register -Remove }
if (Get-ScheduledTask -TaskName 'MySQL backup', 'MySQL binary logs' -ErrorAction SilentlyContinue) { throw 'The tasks were not removed' }
Write-Host 'The scheduled tasks were registered, ran and were removed.'
