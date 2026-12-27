<#
.SYNOPSIS
  Runs the linter and the unit tests. Takes seconds and does not need MySQL.
.DESCRIPTION
  Install the two modules once:
  Install-Module PSScriptAnalyzer -RequiredVersion 1.24.0 -Scope CurrentUser
  Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -SkipPublisherCheck
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot
Import-Module PSScriptAnalyzer -MinimumVersion 1.24.0
Import-Module Pester -MinimumVersion 5.7.1
$findings = @(Invoke-ScriptAnalyzer -Path $project -Recurse -Settings (Join-Path $project 'PSScriptAnalyzerSettings.psd1'))
$findings | Format-Table RuleName, ScriptName, Line, Message -AutoSize -Wrap | Out-Host
$options = New-PesterConfiguration
$options.Run.Path = Join-Path $PSScriptRoot 'unit'
$options.Run.PassThru = $true
$result = Invoke-Pester -Configuration $options
Write-Host "Linter: $($findings.Count) finding(s). Unit tests: $($result.PassedCount) passed, $($result.FailedCount) failed."
if ($findings.Count -or $result.Result -ne 'Passed') { exit 1 }
