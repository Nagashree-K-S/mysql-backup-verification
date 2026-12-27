function ConvertTo-LogNumber([string]$Name) {
    if ($Name -notmatch '^(.+)\.(\d{6,})$') { throw "Unexpected binary log name: $Name" }
    return [pscustomobject]@{ Base = $Matches[1]; Number = [long]$Matches[2] }
}

function Get-LogPosition($Config, [string]$Connection) {
    $version = [version](@(Invoke-Sql $Config $Connection 'SELECT VERSION()')[0] -replace '^(\d+\.\d+\.\d+).*$', '$1')
    $statement = if ($version -ge [version]'8.2.0') { 'SHOW BINARY LOG STATUS' } else { 'SHOW MASTER STATUS' }
    $row = @(Invoke-Sql $Config $Connection $statement)
    if ($row.Count -eq 0) { throw 'Binary logging is off, so the server cannot be restored to a point in time. Turn on log_bin.' }
    $fields = $row[0].Split("`t")
    return [pscustomobject]@{ File = $fields[0]; Position = [long]$fields[1]; Statement = $statement }
}

function Get-ArchiveFolder {
    # The logs that continue a backup. When the source restarts its logs, the names begin again at 000001, so
    # the old folder is set aside as <uuid>-reset-<time>. A backup finished before that time belongs to it, and
    # must never be combined with the new logs of the same name.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Manifest)
    $uuid = $Manifest.variables.server_uuid
    $root = Join-Path $Config.BackupRoot 'binlog'
    $finished = (ConvertFrom-UtcText $Manifest.finishedUtc).ToString('yyyyMMddTHHmmssZ')
    $aside = @(Get-ChildItem -LiteralPath $root -Directory -Filter "$uuid-reset-*" | Where-Object { $_.Name.Substring("$uuid-reset-".Length) -ge $finished } | Sort-Object Name)
    if ($aside.Count) { return $aside[0].FullName }
    return Join-Path $root $uuid
}

function Get-LogChain {
    # The archived logs from one file to another, or an error if any is missing.
    param([Parameter(Mandatory)][string]$Archive, [Parameter(Mandatory)][string]$From, [string]$To)
    $first = ConvertTo-LogNumber $From
    if ($To -and (ConvertTo-LogNumber $To).Base -ne $first.Base) { throw "$To is not one of the archived logs, which are named $($first.Base).000001 and so on" }
    $have = @{}
    if (Test-Path -LiteralPath $archive) {
        foreach ($file in Get-ChildItem -LiteralPath $archive -File | Where-Object Name -Match '\.\d{6,}$') {
            $parsed = ConvertTo-LogNumber $file.Name
            if ($parsed.Base -eq $first.Base) { $have[$parsed.Number] = $file.Name }
        }
    }
    $last = if ($To) { (ConvertTo-LogNumber $To).Number } elseif ($have.Count) { [long]($have.Keys | Measure-Object -Maximum).Maximum } else { $first.Number }
    $chain = for ($number = $first.Number; $number -le $last; $number++) {
        if (-not $have.ContainsKey($number)) {
            $end = if ($number -gt $first.Number) { $name = $have[$number - 1]; " The last position that can be reached is ${name}:$((Get-Item -LiteralPath (Join-Path $Archive $name)).Length)." }
            throw "Binary log $($first.Base).$($number.ToString('000000')) is missing from the archive, so changes after it cannot be recovered.$end"
        }
        $have[$number]
    }
    return [pscustomobject]@{ Folder = $Archive; Files = @($chain) }
}

function Invoke-LogReplay {
    # Applies archived changes to a restored server, up to a position or a UTC time.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Connection, [Parameter(Mandatory)]$Chain,
          [Parameter(Mandatory)][long]$StartPosition, [Nullable[long]]$StopPosition, [string]$StopTime)
    # Bare names from inside the folder, in groups, to stay below the Windows command length limit.
    $size = 1500
    for ($i = 0; $i -lt $Chain.Files.Count; $i += $size) {
        $files = @($Chain.Files[$i..([Math]::Min($i + $size, $Chain.Files.Count) - 1)])
        # GTIDs are left out: the restored server is a separate copy, not a replica.
        $arguments = @('--skip-gtids')
        if ($i -eq 0) { $arguments += "--start-position=$StartPosition" }
        if ($null -ne $StopPosition -and $i + $size -ge $Chain.Files.Count) { $arguments += "--stop-position=$StopPosition" }
        if ($StopTime) { $arguments += "--stop-datetime=$StopTime" }
        # mysqlbinlog reads times in the local zone, so TZ makes that UTC.
        $reader = Start-Native (Get-Tool $Config mysqlbinlog) ($arguments + $files) $Chain.Folder @{ TZ = 'UTC0' }
        $writer = Start-Native (Get-Tool $Config mysql) @("--defaults-file=$Connection", '--binary-mode', '--max-allowed-packet=1G') $null @{}
        try {
            $reader.StandardInput.Close()
            $readerErrors = $reader.StandardError.ReadToEndAsync()
            $writerOutput = $writer.StandardOutput.ReadToEndAsync()
            $writerErrors = $writer.StandardError.ReadToEndAsync()
            # Raw bytes: a PowerShell pipe would convert them to text and damage them.
            try { $reader.StandardOutput.BaseStream.CopyTo($writer.StandardInput.BaseStream, 1MB); $writer.StandardInput.BaseStream.Flush() }
            catch [IO.IOException] { if (-not $reader.HasExited) { $reader.Kill() } }
            try { $writer.StandardInput.Close() } catch [IO.IOException] { Write-Verbose 'mysql had already stopped.' }
            $writer.WaitForExit(); $reader.WaitForExit()
            $null = $writerOutput.Result
            if ($writer.ExitCode -ne 0) { throw "Replaying the binary logs failed: $($writerErrors.Result.Trim())" }
            if ($reader.ExitCode -ne 0) { throw "Reading the binary logs failed: $($readerErrors.Result.Trim())" }
        } finally { $reader.Dispose(); $writer.Dispose() }
    }
}
