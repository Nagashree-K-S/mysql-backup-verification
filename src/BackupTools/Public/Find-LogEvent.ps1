function Find-LogEvent {
    <#
    .SYNOPSIS
      Finds statements in the archived binary logs, with the position just before each one.
    #>
    # Finds statements in the archived logs and the position just before each one.
    # Row changes are left out unless asked for: decoding them takes minutes on a busy server.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Pattern, [string]$Since, [switch]$IncludeRows)
    $options = @('--base64-output=DECODE-ROWS')
    if ($IncludeRows) { $options += '--verbose' }
    $from = if ($Since) { ConvertFrom-UtcText $Since } else { $null }
    if ($from) { $options += "--start-datetime=$($from.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture))" }
    try { $uuid = @(Invoke-Sql $Config $Config.SourceConnection 'SELECT @@server_uuid')[0] } catch {
        # The source may be down, which is when a search matters most.
        $newest = @(Get-BackupList $Config) | Select-Object -Last 1
        if (-not $newest) { throw }
        $uuid = $newest.Manifest.variables.server_uuid
    }
    $archive = Join-Path $Config.BackupRoot "binlog/$uuid"
    if (-not (Test-Path -LiteralPath $archive)) { throw "No binary logs are archived in $archive" }
    foreach ($file in Get-ChildItem -LiteralPath $archive -File | Where-Object Name -Match '\.\d{6,}$' | Sort-Object { (ConvertTo-LogNumber $_.Name).Number }) {
        $reader = Start-Native (Get-Tool $Config mysqlbinlog) ($options + $file.Name) $archive @{ TZ = 'UTC0' }
        try {
            $reader.StandardInput.Close()
            $errors = $reader.StandardError.ReadToEndAsync()
            $at = $start = $time = $null
            while ($null -ne ($line = $reader.StandardOutput.ReadLine())) {
                if ($line -match '^# at (\d+)$') { $at = $Matches[1] }
                elseif ($line -match '^#(\d{6}) +(\d+:\d\d:\d\d) server id') {
                    $time = [DateTime]::ParseExact("$($Matches[1]) $($Matches[2].PadLeft(8, '0'))", 'yyMMdd HH:mm:ss', [cultureinfo]::InvariantCulture)
                    # Every transaction begins with one of these, so stopping here leaves it out completely.
                    if ($line -match '\t(Anonymous_GTID|GTID)\t') { $start = $at }
                }
                elseif ($line -notmatch '^(#|/\*!|SET @@|BEGIN)' -and $line -match $Pattern -or $line -match '^### ' -and $line -match $Pattern) {
                    [pscustomobject]@{ TimeUtc = ConvertTo-UtcText $time; StopAtPosition = "$($file.Name):$start"; Statement = $line.Trim() }
                }
            }
            $reader.WaitForExit()
            if ($reader.ExitCode -ne 0) { throw "Reading $($file.Name) failed: $($errors.Result.Trim())" }
        } finally { $reader.Dispose() }
    }
}
