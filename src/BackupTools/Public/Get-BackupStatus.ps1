function Get-BackupStatus {
    <#
    .SYNOPSIS
      Judges the backups on disk: healthy or not, the problems, and how far recovery reaches.
    #>
    # Judges what is on disk, so it also notices a job that never ran.
    param([Parameter(Mandatory)]$Config)
    $now = Get-UtcNow
    $backups = @(Get-BackupList $Config)
    $problems = New-Object Collections.Generic.List[string]
    $good = @($backups | Where-Object Verified) | Select-Object -Last 1
    if (-not $good) { $problems.Add('There is no verified backup') }
    elseif (($now - (ConvertFrom-UtcText $good.Manifest.finishedUtc)).TotalHours -gt $Config.MaxBackupAgeHours) { $problems.Add("The newest verified backup is older than $($Config.MaxBackupAgeHours) hours") }
    if ($backups.Count) {
        $last = $backups[-1]
        if (-not $last.Verification) { $problems.Add("Backup $($last.Id) has not been verified") }
        elseif (-not $last.Verified) { $problems.Add("Backup $($last.Id) failed: $(@($last.Verification.problems) -join '; ')") }
        # A backup that can be used is what counts, so its own logs are checked, for gaps as well.
        $base = if ($good) { $good } else { $last }
        $archive = Get-ArchiveFolder $Config $base.Manifest
        $state = Join-Path $archive 'state.json'
        $reached = if (Test-Path -LiteralPath $state) { (Read-JsonFile $state).copiedThroughUtc } else { $null }
        if (-not $reached) { $problems.Add('No binary logs are archived') }
        elseif ($archive -like '*-reset-*') { $problems.Add("The source has restarted its binary logs since backup $($base.Id), so later changes cannot be recovered. Take a new full backup now") }
        elseif (($now - (ConvertFrom-UtcText $reached)).TotalMinutes -gt $Config.MaxLogAgeMinutes) { $problems.Add("Binary logs were last copied at $reached") }
        if ($reached) { try { $null = Get-LogChain $archive $base.Manifest.startLog.file } catch { $problems.Add($_.Exception.Message); $reached = $null } }
    } else { $reached = $null }
    if ($Config.SecondCopy) {
        $problem = try { Get-SecondCopyProblem $Config $good } catch { "The second copy could not be checked. $($_.Exception.Message)" }
        if ($problem) { $problems.Add($problem) }
    }
    if ((Get-FreeSpace $Config.BackupRoot) -lt $Config.MinFreeGB * 1GB) { $problems.Add("Less than $($Config.MinFreeGB) GB of disk space is free") }
    return [pscustomobject]@{ Healthy = $problems.Count -eq 0; Problems = @($problems); RecoverableToUtc = $reached; Backups = $backups }
}
