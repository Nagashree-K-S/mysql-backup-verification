function Write-BackupReport {
    <#
    .SYNOPSIS
      Writes report.html for people and status.json for monitoring, and returns the status.
    #>
    param([Parameter(Mandatory)]$Config)
    $status = Get-BackupStatus $Config
    function Protect-Html($Text) { return [Net.WebUtility]::HtmlEncode("$Text") }
    $rows = foreach ($backup in @($status.Backups | Sort-Object Id -Descending)) {
        $m = $backup.Manifest; $check = $backup.Verification
        $result = if (-not $check) { '<td>Not checked</td>' } elseif ($check.passed) { '<td class="ok">Passed</td>' } else { '<td class="bad">Failed</td>' }
        $notes = @($m.warnings) + @(if ($check) { $check.problems }) | Where-Object { $_ }
        '<tr><td>{0}</td><td>{1}</td><td>{2:N1} MB</td><td>{3} s</td>{4}<td>{5}</td><td>{6}</td></tr>' -f (Protect-Html $m.startedUtc), (Protect-Html $m.variables.version),
            ($m.backupBytes / 1MB), $m.seconds, $result, $(if ($check -and $check.restoreSeconds) { "$($check.restoreSeconds) s" } else { '-' }), (Protect-Html ($notes -join '; '))
    }
    $summary = if ($status.Healthy) { '<p class="ok"><strong>Healthy.</strong> The newest backup was restored and matched the source.</p>' }
        else { '<div class="bad"><strong>Needs attention</strong><ul>' + (($status.Problems | ForEach-Object { "<li>$(Protect-Html $_)</li>" }) -join '') + '</ul></div>' }
    $path = Join-Path $Config.BackupRoot 'report.html'
    Write-TextFile $path @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>MySQL backup report</title><style>
body{font:15px/1.5 system-ui,sans-serif;margin:2rem auto;max-width:1100px;padding:0 1rem;color:#1c2430;background:#fff}
table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:.5rem .7rem;border-bottom:1px solid #d9dee5;vertical-align:top}
.ok{color:#17663a}.bad{color:#a32020}
</style></head><body>
<h1>MySQL backup report</h1>
<p>Created $(ConvertTo-UtcText (Get-UtcNow)). All times are UTC.</p>
$summary
<p>Changes can be recovered up to: <strong>$(if ($status.RecoverableToUtc) { Protect-Html $status.RecoverableToUtc } else { 'unknown' })</strong></p>
<table><thead><tr><th>Backup</th><th>MySQL</th><th>Size</th><th>Backup time</th><th>Restore test</th><th>Restore time</th><th>Notes</th></tr></thead>
<tbody>$($rows -join "`n")</tbody></table>
</body></html>
"@
    # The same facts for monitoring systems.
    $good = @($status.Backups | Where-Object Verified) | Select-Object -Last 1
    Write-JsonFile (Join-Path $Config.BackupRoot 'status.json') ([ordered]@{
        checkedUtc = ConvertTo-UtcText (Get-UtcNow); healthy = $status.Healthy; problems = $status.Problems; recoverableToUtc = $status.RecoverableToUtc
        newestVerified = if ($good) { [ordered]@{ id = $good.Id; finishedUtc = $good.Manifest.finishedUtc; backupBytes = $good.Manifest.backupBytes; seconds = $good.Manifest.seconds; restoreSeconds = $good.Verification.restoreSeconds } }
    })
    return $status
}
