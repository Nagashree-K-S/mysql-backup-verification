function Copy-BinaryLog {
    <#
    .SYNOPSIS
      Closes the current binary log on the source and archives every finished log.
    .PARAMETER Always
      Also closes a log without changes. A backup needs this for the log that holds its checkpoint.
    #>
    # Closes the current binary log and copies every finished one that is not in the archive yet.
    param([Parameter(Mandatory)]$Config, [switch]$Always)
    $lock = Enter-BackupLock $Config 'logs' 60
    try {
        $source = $Config.SourceConnection
        $uuid = @(Invoke-Sql $Config $source 'SELECT @@server_uuid')[0]
        $archive = Join-Path $Config.BackupRoot "binlog/$uuid"
        $null = New-Item -ItemType Directory -Force -Path $archive
        $stateFile = Join-Path $archive 'state.json'
        $state = if (Test-Path -LiteralPath $stateFile) { Read-JsonFile $stateFile } else { $null }

        $now = ConvertFrom-UtcText @(Invoke-Sql $Config $source "SELECT DATE_FORMAT(UTC_TIMESTAMP(), '%Y-%m-%d %H:%i:%s')")[0]
        $current = Get-LogPosition $Config $source
        # An idle server would otherwise collect thousands of empty logs. A backup uses
        # -Always, because it needs the log that contains its checkpoint, even an empty one.
        $idle = -not $Always -and $state -and $state.openFile -eq $current.File -and [long]$state.openPosition -eq $current.Position
        if (-not $idle) {
            $null = Invoke-Sql $Config $source 'FLUSH BINARY LOGS'
            $current = Get-LogPosition $Config $source
        }
        $open = ConvertTo-LogNumber $current.File
        $logs = @(Invoke-Sql $Config $source 'SHOW BINARY LOGS' | ForEach-Object {
            $fields = $_.Split("`t")
            # An encrypted log has a 512-byte header on the server that the decrypted copy does not have.
            $header = if ($fields.Count -gt 2 -and $fields[2] -eq 'Yes') { 512 } else { 0 }
            [pscustomobject]@{ Name = $fields[0]; Bytes = [long]$fields[1] - $header; Number = (ConvertTo-LogNumber $fields[0]).Number }
        } | Where-Object { $_.Number -lt $open.Number } | Sort-Object Number)

        # A name we already have with another size means RESET was run on the source.
        $reset = $state -and ((ConvertTo-LogNumber $state.openFile).Base -ne $open.Base -or (ConvertTo-LogNumber $state.openFile).Number -gt $open.Number)
        foreach ($log in $logs) {
            $have = Join-Path $archive $log.Name
            if ((Test-Path -LiteralPath $have) -and (Get-Item -LiteralPath $have).Length -ne $log.Bytes) { $reset = $true }
        }
        if ($reset) {
            $old = "$archive-reset-$((Get-UtcNow).ToString('yyyyMMddTHHmmssZ'))"
            Move-Item -LiteralPath $archive -Destination $old
            throw "The source has restarted its binary logs from the beginning. The old archive was kept as $old. Take a new full backup now; older backups can no longer be rolled forward."
        }

        $missing = @($logs | Where-Object { -not (Test-Path -LiteralPath (Join-Path $archive $_.Name)) })
        if ($missing.Count) {
            $incoming = Join-Path $archive 'incoming'
            if (Test-Path -LiteralPath $incoming) { Remove-Item -LiteralPath $incoming -Recurse -Force }
            $null = New-Item -ItemType Directory -Path $incoming
            foreach ($log in $missing) {
                $result = Invoke-Native (Get-Tool $Config mysqlbinlog) @("--defaults-file=$source", '--read-from-remote-server', '--raw', "--result-file=$incoming\", $log.Name)
                $copy = Join-Path $incoming $log.Name
                if ($result.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $copy)) { throw "Could not copy $($log.Name): $($result.Errors)" }
                if ((Get-Item -LiteralPath $copy).Length -ne $log.Bytes) { throw "The copy of $($log.Name) has the wrong size" }
                Move-Item -LiteralPath $copy -Destination (Join-Path $archive $log.Name)
            }
            Remove-Item -LiteralPath $incoming -Recurse -Force
        }
        # Gaps are possible if the source deleted a log before it was copied.
        $gap = $false
        if ($state -and $logs.Count -and $logs[0].Number -gt (ConvertTo-LogNumber $state.openFile).Number) { $gap = $true }
        $archiveId = if ($state) { Get-Value $state 'archiveId' }
        if (-not $archiveId) { $archiveId = [guid]::NewGuid().ToString() }
        Write-JsonFile $stateFile ([ordered]@{ archiveId = $archiveId; copiedThroughUtc = ConvertTo-UtcText $now; openFile = $current.File; openPosition = $current.Position })
        if ($gap) { throw 'The source deleted binary logs before they were copied. Take a new full backup now, and increase binlog_expire_logs_seconds or copy more often.' }
        return [pscustomobject]@{ Copied = $missing.Count; CopiedThroughUtc = ConvertTo-UtcText $now }
    } finally { $lock.Dispose() }
}
