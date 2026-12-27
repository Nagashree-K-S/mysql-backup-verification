function Test-FullBackup {
    <#
    .SYNOPSIS
      Restores a backup to a temporary server and compares it with what the source held.
    .PARAMETER Id
      The backup to check. The newest one if left out.
    #>
    # Restores a backup, rolls it forward to its checkpoint, and compares it with the source.
    param([Parameter(Mandatory)]$Config, [string]$Id)
    $lock = Enter-BackupLock $Config 'backup' 5
    $server = $null
    try {
        Remove-Leftover $Config
        $backup = @(Get-BackupList $Config | Where-Object { -not $Id -or $_.Id -eq $Id }) | Select-Object -Last 1
        if (-not $backup) { throw "There is no finished backup$(if ($Id) { " named $Id" })" }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $problems = @(); $restoreSeconds = $null
        try {
            $problems = @(Test-BackupFile $backup)
            if (-not $problems) {
                $m = $backup.Manifest
                $chain = Get-LogChain (Get-ArchiveFolder $Config $m) $m.startLog.file $m.checkpoint.file
                $server = Restore-FullBackup $Config $backup (Join-Path $Config.BackupRoot "work/verify-$($backup.Id)-$([guid]::NewGuid().ToString('N').Substring(0, 6))")
                if ($m.startLog.file -ne $m.checkpoint.file -or [long]$m.startLog.position -ne [long]$m.checkpoint.position) {
                    Invoke-LogReplay $Config $server.Connection $chain $m.startLog.position -StopPosition $m.checkpoint.position
                }
                $restoreSeconds = [Math]::Round($timer.Elapsed.TotalSeconds, 1)
                $problems = @(Compare-Fingerprint $m (Get-Fingerprint $Config $server.Connection))
                foreach ($assertion in $Config.Assertions) {
                    try { $actual = (Invoke-Sql $Config $server.Connection $assertion.Sql) -join "`n" } catch { $actual = $_.Exception.Message }
                    if ($actual -ne "$($assertion.Expected)") { $problems += "$($assertion.Name): expected '$($assertion.Expected)', got '$actual'" }
                }
            }
        } catch { $problems = @($_.Exception.Message) }
        $passed = $problems.Count -eq 0
        Write-JsonFile (Join-Path $backup.Path 'verification.json') ([ordered]@{
            passed = $passed; checkedUtc = ConvertTo-UtcText (Get-UtcNow); restoreSeconds = $restoreSeconds; tables = @($backup.Manifest.tables).Count; problems = $problems })
        Write-BackupLog $Config "Verification of $($backup.Id) $(if ($passed) { "passed. Restored in $restoreSeconds s" } else { "FAILED. $($problems -join '; ')" })"
        return [pscustomobject]@{ Id = $backup.Id; Passed = $passed; Problems = $problems; RestoreSeconds = $restoreSeconds }
    } finally {
        if ($server) { Stop-IsolatedServer $Config $server -RemoveFiles }
        $lock.Dispose()
    }
}
