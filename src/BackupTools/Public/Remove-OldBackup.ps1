function Remove-OldBackup {
    <#
    .SYNOPSIS
      Deletes backups, binary logs and log files that are no longer needed.
    .DESCRIPTION
      Deletes nothing until KeepVerified newer backups have passed their check.
    #>
    # Keeps the newest verified backups and everything newer than the oldest of them.
    param([Parameter(Mandatory)]$Config)
    $lock = Enter-BackupLock $Config 'backup' 5
    $logs = $null
    try {
        $logs = Enter-BackupLock $Config 'logs' 60
        $oldLog = (Get-UtcNow).AddMonths(-12).ToString('yyyy-MM')
        Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'log') -File | Where-Object { $_.Name -match '^(\d{4}-\d{2})\.log$' -and $Matches[1] -lt $oldLog } | Remove-Item -Force
        $backups = @(Get-BackupList $Config)
        $verified = @($backups | Where-Object Verified)
        # Without enough proven backups, nothing is deleted.
        if ($verified.Count -lt $Config.KeepVerified) { return }
        $oldest = $verified[-$Config.KeepVerified]
        foreach ($backup in $backups | Where-Object { $_.Id -lt $oldest.Id }) {
            Remove-Item -LiteralPath $backup.Path -Recurse -Force
            Write-BackupLog $Config "Deleted old backup $($backup.Id)"
        }
        $first = ConvertTo-LogNumber $oldest.Manifest.startLog.file
        $archive = Get-ArchiveFolder $Config $oldest.Manifest
        foreach ($file in Get-ChildItem -LiteralPath $archive -File | Where-Object Name -Match '\.\d{6,}$') {
            $log = ConvertTo-LogNumber $file.Name
            if ($log.Base -eq $first.Base -and $log.Number -lt $first.Number) { Remove-Item -LiteralPath $file.FullName -Force }
        }
        # Archives set aside before the oldest kept backup began continue no backup any more.
        foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'binlog') -Directory | Where-Object { $_.Name -match '-reset-(\d{8}T\d{6}Z)$' -and $Matches[1] -le $oldest.Id }) {
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force
            Write-BackupLog $Config "Deleted old binary logs $($folder.Name)"
        }
    } finally { if ($logs) { $logs.Dispose() }; $lock.Dispose() }
}
