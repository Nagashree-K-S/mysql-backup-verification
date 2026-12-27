function Restore-ToPoint {
    <#
    .SYNOPSIS
      Rebuilds the database as it was at a moment, on a new server that keeps running.
    #>
    # Rebuilds the database as it was at a moment, on a new server. The source is never changed.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Directory, [string]$StopAt, [string]$StopAtPosition, [switch]$Latest, [string]$BackupId)
    if (@($StopAt, $StopAtPosition | Where-Object { $_ }).Count + [int][bool]$Latest -ne 1) { throw 'Give exactly one of -StopAt, -StopAtPosition or -Latest' }
    $backups = @(Get-BackupList $Config)
    $current = if ($backups.Count) { Join-Path $Config.BackupRoot "binlog/$($backups[-1].Manifest.variables.server_uuid)" }
    if ($BackupId) {
        $backups = @($backups | Where-Object Id -EQ $BackupId)
        if (-not $backups.Count) { throw "There is no finished backup named $BackupId" }
    }
    $stopTime = $null; $stopFile = $null; $stopPosition = $null
    if ($StopAt) {
        $moment = ConvertFrom-UtcText $StopAt
        $backups = @($backups | Where-Object { (ConvertFrom-UtcText $_.Manifest.finishedUtc) -le $moment })
        $stopTime = $moment.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
    } elseif ($StopAtPosition) {
        if ($StopAtPosition -notmatch '^(.+\.\d{6,}):(\d+)$') { throw 'Give a position in the form binlog.000012:345' }
        $stopFile = $Matches[1]; $stopPosition = [long]$Matches[2]
        $stopNumber = (ConvertTo-LogNumber $stopFile).Number
        # A position means the current logs, as shown by Find-LogEvent, unless a backup from before a restart is named.
        if (-not $BackupId) { $backups = @($backups | Where-Object { (Get-ArchiveFolder $Config $_.Manifest) -eq $current }) }
        $backups = @($backups | Where-Object {
            $n = (ConvertTo-LogNumber $_.Manifest.startLog.file).Number
            $n -lt $stopNumber -or ($n -eq $stopNumber -and [long]$_.Manifest.startLog.position -le $stopPosition) })
    }
    if (-not $backups.Count) { throw 'No backup was finished before that point' }
    # A backup that has proved itself is better than a newer one that has not.
    $good = @($backups | Where-Object Verified)
    $usable = @($backups | Where-Object { -not $_.Verification })
    $backup = if ($BackupId) { $backups[0] } elseif ($good.Count) { $good[-1] } elseif ($usable.Count) { $usable[-1] }
        else { throw "Every backup before that point has failed verification: $($backups.Id -join ', '). The reasons are in the report. To use one anyway, name it with -BackupId." }
    if (-not $backup.Verified) { Write-BackupLog $Config "Warning: $($backup.Id) $(if ($backup.Verification) { "failed verification: $(@($backup.Verification.problems) -join '; ')" } else { 'has not been verified' })" }
    $damage = @(Test-BackupFile $backup)
    if ($damage) { throw "Backup $($backup.Id) cannot be used: $($damage -join '; ')" }

    $archive = Get-ArchiveFolder $Config $backup.Manifest
    $restarted = $archive -like '*-reset-*'
    $state = Join-Path $archive 'state.json'
    $reached = if (Test-Path -LiteralPath $state) { (Read-JsonFile $state).copiedThroughUtc } else { $null }
    if ($StopAt -and (-not $reached -or $moment -gt (ConvertFrom-UtcText $reached))) {
        throw "The archived logs only reach $(if ($reached) { $reached } else { 'the backup itself' }). $(if ($restarted) { 'The source restarted its logs after that, so nothing later can be added to this backup.' } else { 'Run Copy-BinaryLogs.ps1 first, or use -Latest.' })"
    }
    if ($Latest -and $restarted) { Write-BackupLog $Config "Warning: the source restarted its logs after $($backup.Id), so this restore ends at $reached" }
    $chain = Get-LogChain $archive $backup.Manifest.startLog.file $stopFile
    if ($stopFile) {
        $size = (Get-Item -LiteralPath (Join-Path $archive $chain.Files[-1])).Length
        if ($stopPosition -lt 4 -or $stopPosition -gt $size) { throw "$stopFile has no position $stopPosition. It ends at $size." }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Write-BackupLog $Config "Restoring $($backup.Id) with $($chain.Files.Count) binary log(s)"
    $server = Restore-FullBackup $Config $backup $Directory
    try { Invoke-LogReplay $Config $server.Connection $chain $backup.Manifest.startLog.position -StopPosition $stopPosition -StopTime $stopTime }
    catch { Stop-IsolatedServer $Config $server; throw }
    Write-BackupLog $Config "Restored to $Directory in $([Math]::Round($timer.Elapsed.TotalSeconds)) s"
    return $server
}
