function Sync-SecondCopy {
    <#
    .SYNOPSIS
      Copies verified backups and binary logs to the SecondCopy folder, and reads them back.
    .PARAMETER LogsOnly
      Copies only the binary logs, which is quick enough for the frequent job.
    #>
    param([Parameter(Mandatory)]$Config, [switch]$LogsOnly)
    if (-not $Config.SecondCopy) { return }
    if (-not (Test-Path -LiteralPath $Config.SecondCopy -PathType Container)) {
        if ((Test-Path -LiteralPath $Config.SecondCopy) -or -not (Test-Path -LiteralPath (Split-Path $Config.SecondCopy))) { throw "The second copy in $($Config.SecondCopy) cannot be reached" }
        $null = New-Item -ItemType Directory -Path $Config.SecondCopy
        # Only a folder made here is restricted. The permissions of an existing one belong to whoever made it.
        Protect-Path $Config.SecondCopy
    }
    $target = Get-SecondCopyConfig $Config
    foreach ($folder in 'full', 'binlog', 'log', 'work') { $null = New-Item -ItemType Directory -Force -Path (Join-Path $target.BackupRoot $folder) }
    if ((Get-FreeSpace $target.BackupRoot) -lt $Config.MinFreeGB * 1GB) { throw "Less than $($Config.MinFreeGB) GB of disk space is free in $($Config.SecondCopy)" }

    $lock = Enter-BackupLock $Config 'copy-logs' 60
    try { Copy-LogArchive $Config $target } finally { $lock.Dispose() }
    if ($LogsOnly) { return }

    $lock = Enter-BackupLock $Config 'copy-full'
    try {
        $there = @(Get-BackupList $target | ForEach-Object Id)
        # Only proven backups. Going from old to new leaves a usable set if this is interrupted.
        $missing = @(Get-BackupList $Config | Where-Object { $_.Verified -and $_.Id -notin $there } | Select-Object -Last $Config.KeepVerified)
        foreach ($backup in $missing) {
            # Without its own logs, a restore from the second copy would continue with those of another series.
            $logs = Split-Path (Get-ArchiveFolder $Config $backup.Manifest) -Leaf
            if ((Split-Path (Get-ArchiveFolder $target $backup.Manifest) -Leaf) -ne $logs -or -not (Test-Path -LiteralPath (Join-Path $target.BackupRoot "binlog/$logs"))) {
                throw "The second copy lacks the binary logs of $($backup.Id). Run Copy-BinaryLogs.ps1 and try again."
            }
            $free = Get-FreeSpace $target.BackupRoot
            $needed = [long]$backup.Manifest.backupBytes + [long]($Config.MinFreeGB * 1GB)
            if ($free -lt $needed) { throw ('Not enough disk space for the second copy: {0:N1} GB free, {1:N1} GB needed' -f ($free / 1GB), ($needed / 1GB)) }
            $final = Join-Path $target.BackupRoot "full/$($backup.Id)"
            $partial = "$final.partial"
            if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Recurse -Force }
            Copy-Item -LiteralPath $backup.Path -Destination $partial -Recurse
            $damage = @(Test-BackupFile ([pscustomobject]@{ Path = $partial; Manifest = $backup.Manifest }))
            if ($damage) { Remove-Item -LiteralPath $partial -Recurse -Force; throw "The second copy of $($backup.Id) is damaged: $($damage -join '; ')" }
            Move-Item -LiteralPath $partial -Destination $final
            Write-BackupLog $Config "Copied $($backup.Id) to $($Config.SecondCopy)"
        }
        # The same rule, applied to what the second copy holds. It is never a mirror, so losing
        # the first folder cannot empty the second.
        Remove-OldBackup $target
    } finally { $lock.Dispose() }
}
