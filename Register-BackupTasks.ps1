<#
.SYNOPSIS
  Adds two tasks to Windows Task Scheduler: a daily backup and frequent log copying.
  They run as you. Use -WhatIf to see them first.
.PARAMETER DailyAt
  Local time of the daily backup.
.PARAMETER LogMinutes
  Minutes between two log copies.
.PARAMETER WhenLoggedOff
  Also runs the tasks while nobody is logged on, as a server needs. Run PowerShell as administrator
  for this. Such tasks have no password, so they cannot reach a network share.
.PARAMETER Remove
  Removes both tasks.
.PARAMETER ConfigPath
  The settings file. config.psd1 beside this script if left out.
#>
[CmdletBinding(SupportsShouldProcess)]
param([DateTime]$DailyAt = '01:00', [ValidateRange(5, 1440)][int]$LogMinutes = 15, [switch]$WhenLoggedOff, [switch]$Remove, [string]$ConfigPath)
$ErrorActionPreference = 'Stop'
$backupTask = 'MySQL backup'
$logTask = 'MySQL binary logs'
if ($Remove) {
    foreach ($name in $backupTask, $logTask) {
        if ((Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($name, 'Remove scheduled task')) {
            Unregister-ScheduledTask -TaskName $name -Confirm:$false
            Write-Host "Removed '$name'"
        }
    }
    return
}
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config.psd1' }
Import-Module (Join-Path $PSScriptRoot 'src/BackupTools/BackupTools.psd1') -Force
$config = Import-BackupConfig $ConfigPath
$configFile = (Resolve-Path -LiteralPath $ConfigPath).ProviderPath
if ($WhenLoggedOff -and $config.SecondCopy -like '\\*') { throw 'A task that runs while you are logged off cannot reach the network share in SecondCopy. Use a local disk, or leave out -WhenLoggedOff.' }
function Get-JobAction([string]$Script) {
    New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot $Script)`" -ConfigPath `"$configFile`""
}
# StartWhenAvailable runs a job that was missed because the computer was off.
# Without the battery settings, Windows skips the jobs on a laptop that is not plugged in, and stops running ones.
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 6)
$logon = if ($WhenLoggedOff) { 'S4U' } else { 'Interactive' }
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType $logon
$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes $LogMinutes)
$tasks = @(
    @{ TaskName = $backupTask; Action = Get-JobAction 'Invoke-BackupJob.ps1'; Trigger = New-ScheduledTaskTrigger -Daily -At $DailyAt; Text = "every day at $($DailyAt.ToString('HH:mm'))" }
    @{ TaskName = $logTask; Action = Get-JobAction 'Copy-BinaryLogs.ps1'; Trigger = $repeat; Text = "every $LogMinutes minutes" }
)
foreach ($task in $tasks) {
    if ($PSCmdlet.ShouldProcess("$($task.TaskName), $($task.Text)", 'Register scheduled task')) {
        $null = Register-ScheduledTask -TaskName $task.TaskName -Action $task.Action -Trigger $task.Trigger -Settings $settings -Principal $principal -Force
        Write-Host "Registered '$($task.TaskName)', $($task.Text)"
    }
}
