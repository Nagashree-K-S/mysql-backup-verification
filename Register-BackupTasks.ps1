<#
.SYNOPSIS
  Adds two tasks to Windows Task Scheduler: a daily backup and frequent log copying.
  They run as you, while you are logged on. Use -WhatIf to see them first.
#>
[CmdletBinding(SupportsShouldProcess)]
param([DateTime]$DailyAt = '01:00', [ValidateRange(5, 1440)][int]$LogMinutes = 15, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools.psm1') -Force
$null = Import-BackupConfig $ConfigPath
$configFile = (Resolve-Path -LiteralPath $ConfigPath).ProviderPath
function New-JobAction([string]$Script) {
    New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot $Script)`" -ConfigPath `"$configFile`""
}
# StartWhenAvailable runs a job that was missed because the computer was off.
# Without the battery settings, Windows skips the jobs on a laptop that is not plugged in, and stops running ones.
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6)
$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes $LogMinutes)
$tasks = @(
    @{ TaskName = 'MySQL backup'; Action = New-JobAction 'Invoke-BackupJob.ps1'; Trigger = New-ScheduledTaskTrigger -Daily -At $DailyAt; Text = "every day at $($DailyAt.ToString('HH:mm'))" }
    @{ TaskName = 'MySQL binary logs'; Action = New-JobAction 'Copy-BinaryLogs.ps1'; Trigger = $repeat; Text = "every $LogMinutes minutes" }
)
foreach ($task in $tasks) {
    if ($PSCmdlet.ShouldProcess("$($task.TaskName), $($task.Text)", 'Register scheduled task')) {
        $null = Register-ScheduledTask -TaskName $task.TaskName -Action $task.Action -Trigger $task.Trigger -Settings $settings -Force
        Write-Host "Registered '$($task.TaskName)', $($task.Text)"
    }
}
