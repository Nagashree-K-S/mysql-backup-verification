<#
.SYNOPSIS
  Runs all tests. The four groups are independent, so they run at the same time.
  Everything happens on temporary servers; existing MySQL servers are not used.
#>
[CmdletBinding()]
param([string]$MySqlBin = 'C:\Program Files\MySQL\MySQL Server 8.0\bin', [string]$ShellBin = 'C:\Program Files\MySQL\MySQL Shell 8.0\bin')
$ErrorActionPreference = 'Stop'
$timer = [Diagnostics.Stopwatch]::StartNew()
Write-Host (& (Join-Path $MySqlBin 'mysqld.exe') --version)
$groups = foreach ($name in 'Healthy', 'Recovery', 'Failures', 'Logs') {
    $output = [IO.Path]::GetTempFileName(); $errors = [IO.Path]::GetTempFileName()
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot "Group-$name.ps1")`" -MySqlBin `"$MySqlBin`" -ShellBin `"$ShellBin`""
    [pscustomobject]@{ Name = $name; Output = $output; Errors = $errors
        Process = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $output -RedirectStandardError $errors }
}
$failed = 0; $passed = 0
foreach ($group in $groups) {
    $group.Process.WaitForExit()
    $lines = @(Get-Content -LiteralPath $group.Output)
    $good = @($lines -like 'PASS|*').Count
    $bad = @($lines -like 'FAIL|*')
    $problem = Get-Content -Raw -LiteralPath $group.Errors
    if ($good + $bad.Count -eq 0 -or $problem) { $bad += "FAIL|The $($group.Name) group had an error. $problem" }
    Write-Host ("  {0,-10} {1} passed, {2} failed" -f $group.Name, $good, $bad.Count)
    $bad | ForEach-Object { Write-Host "    - $($_.Substring(5))" }
    $passed += $good; $failed += $bad.Count
    Remove-Item -LiteralPath $group.Output, $group.Errors
}
Write-Host ("{0} passed, {1} failed in {2:N0} s" -f $passed, $failed, $timer.Elapsed.TotalSeconds)
if ($failed) { exit 1 }
