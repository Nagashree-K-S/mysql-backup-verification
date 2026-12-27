<#
.SYNOPSIS
  Runs all tests. The groups are independent, so several run at the same time.
  Everything happens on temporary servers; existing MySQL servers are not used.
.PARAMETER Parallel
  How many groups run at once. Each needs up to about 1 GB of memory.
#>
[CmdletBinding()]
param([string]$MySqlBin = 'C:\Program Files\MySQL\MySQL Server 8.0\bin', [string]$ShellBin = 'C:\Program Files\MySQL\MySQL Shell 8.0\bin', [ValidateRange(1, 16)][int]$Parallel = 4)
$ErrorActionPreference = 'Stop'
$timer = [Diagnostics.Stopwatch]::StartNew()
Write-Host (& (Join-Path $MySqlBin 'mysqld.exe') --version)
$running = @()
# The longest groups come first, so that none is left to run alone at the end.
$groups = foreach ($name in 'Restarts', 'Operations', 'Interrupted', 'Failures', 'Healthy', 'Recovery', 'Unusual', 'Logs') {
    while (@($running | Where-Object { -not $_.HasExited }).Count -ge $Parallel) { Start-Sleep -Milliseconds 200 }
    $output = [IO.Path]::GetTempFileName(); $errors = [IO.Path]::GetTempFileName()
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot "Group-$name.ps1")`" -MySqlBin `"$MySqlBin`" -ShellBin `"$ShellBin`""
    $process = Start-Process powershell.exe -ArgumentList $arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput $output -RedirectStandardError $errors
    $running += $process
    [pscustomobject]@{ Name = $name; Output = $output; Errors = $errors; Process = $process }
}
$failed = 0; $passed = 0
foreach ($group in $groups) {
    $group.Process.WaitForExit()
    $lines = @(Get-Content -LiteralPath $group.Output)
    $good = @($lines -like 'PASS|*').Count
    $bad = @($lines -like 'FAIL|*')
    $problem = Get-Content -Raw -LiteralPath $group.Errors
    if ($good + $bad.Count -eq 0 -or $problem) { $bad += "FAIL|The $($group.Name) group had an error. $problem" }
    Write-Host ("  {0,-12} {1} passed, {2} failed" -f $group.Name, $good, $bad.Count)
    $bad | ForEach-Object { Write-Host "    - $($_.Substring(5))" }
    $passed += $good; $failed += $bad.Count
    Remove-Item -LiteralPath $group.Output, $group.Errors
}
Write-Host ("{0} passed, {1} failed in {2:N0} s" -f $passed, $failed, $timer.Elapsed.TotalSeconds)
if ($failed) { exit 1 }
