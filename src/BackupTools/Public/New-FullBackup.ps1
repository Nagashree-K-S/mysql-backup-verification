function New-FullBackup {
    <#
    .SYNOPSIS
      Dumps the source, records checksums at a log position, and returns the id of the backup.
    #>
    param([Parameter(Mandatory)]$Config)
    $lock = Enter-BackupLock $Config 'backup' 5
    $partial = $null
    try {
        Remove-Leftover $Config
        $source = $Config.SourceConnection
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $null = Get-LogPosition $Config $source   # stops early if binary logging is off
        $variables = [ordered]@{}
        foreach ($line in Invoke-Sql $Config $source "SHOW GLOBAL VARIABLES WHERE variable_name IN ('server_uuid','version','lower_case_table_names','character_set_server','collation_server','sql_mode','binlog_format','binlog_expire_logs_seconds','innodb_page_size','partial_revokes')") {
            $name, $value = $line.Split("`t"); $variables[$name] = $value
        }
        $variables.native_password = @(Invoke-Sql $Config $source "SELECT COUNT(*) FROM information_schema.plugins WHERE plugin_name = 'mysql_native_password' AND plugin_status = 'ACTIVE'")[0]
        $dataBytes = [long]@(Invoke-Sql $Config $source "SELECT COALESCE(SUM(data_length + index_length), 0) FROM information_schema.tables WHERE table_type = 'BASE TABLE'")[0]
        $needed = $dataBytes + [long]($Config.MinFreeGB * 1GB)
        $free = Get-FreeSpace $Config.BackupRoot
        if ($free -lt $needed) { throw ('Not enough disk space: {0:N1} GB free, {1:N1} GB needed' -f ($free / 1GB), ($needed / 1GB)) }

        $warnings = New-Object Collections.Generic.List[string]
        $engines = @(Invoke-Sql $Config $source "SELECT CONCAT(table_schema, '.', table_name, ' (', engine, ')') FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND engine <> 'InnoDB' AND table_schema NOT IN ($($script:SystemSchemas))")
        if ($engines) { $warnings.Add("Not InnoDB, so a consistent copy is not guaranteed: $($engines -join ', ')") }
        $byText = Get-TextComparedTable $Config $source
        foreach ($name in $byText.Keys | Where-Object { $byText[$_].Columns }) { $warnings.Add("$name stores FLOAT values ($($byText[$name].Columns -join ', ')). A dump keeps about 6 digits of them. Use DOUBLE or DECIMAL if exact values matter.") }
        foreach ($name in $byText.Keys | Where-Object { $byText[$_].Columns -and -not $byText[$_].HasKey }) { $warnings.Add("$name has FLOAT values and no primary key. Rows changed after the backup cannot be found again, so recovery past such a change fails. Add a primary key.") }
        $broken = @(Get-BrokenView $Config $source)
        if ($broken.Count) { $warnings.Add("Views that use missing tables or columns cannot be restored and were left out: $($broken.Name -join ', '). Their text is in broken-views.sql") }
        if ($variables.binlog_format -ne 'ROW') { $warnings.Add("binlog_format is $($variables.binlog_format). ROW is needed for exact recovery.") }
        if ([long]$variables.binlog_expire_logs_seconds -gt 0 -and [long]$variables.binlog_expire_logs_seconds -lt 86400) { $warnings.Add('The source deletes binary logs after less than one day') }

        # A gap or restart in the logs spoils older backups, not this one, which is the cure. So it is reported and the backup goes on.
        try { $null = Copy-BinaryLog $Config } catch {
            if ($_.Exception.Message -notlike '*Take a new full backup now*') { throw }
            $warnings.Add("Older backups cannot be rolled forward to now. $($_.Exception.Message -replace ' Take a new full backup now.*$', '')")
        }

        $started = Get-UtcNow
        $id = $started.ToString('yyyyMMddTHHmmssZ')
        $final = Join-Path $Config.BackupRoot "full/$id"
        $partial = "$final.partial"
        $null = New-Item -ItemType Directory -Path $partial
        Write-BackupLog $Config "Backup $id started"

        # Grants that point at dropped objects would make the dump fail, so they are left out and reported.
        $exclude = ''
        if ($broken.Count) {
            $exclude = ", excludeTables: $(ConvertTo-Json @($broken.Quoted) -Compress)"
            Write-TextFile "$partial/broken-views.sql" (($broken | ForEach-Object { "-- Definer: $($_.Definer -replace '\s', ' ')`nCREATE VIEW $($_.Quoted) AS $($_.Definition);`n" }) -join "`n")
        }
        $script = "util.dumpInstance($(("$partial/dump").Replace('\', '/') | ConvertTo-Json), {threads: $([int]$Config.Threads), showProgress: false, compatibility: ['strip_invalid_grants']$exclude})"
        $dump = Invoke-Native (Get-Tool $Config mysqlsh) @("--defaults-file=$source", '--js') $script $null @{ MYSQLSH_USER_CONFIG_HOME = (Join-Path $Config.BackupRoot 'work') }
        if ($dump.ExitCode -ne 0 -or -not (Test-Path -LiteralPath "$partial/dump/@.done.json")) {
            throw "The dump failed: $((@("$($dump.Errors)`n$($dump.Output)" -split "`n" | Where-Object { $_ -match 'ERROR|Util\.|MySQL Error' } | Select-Object -Last 3) -join ' ').Trim())"
        }
        $invalid = @("$($dump.Errors)`n$($dump.Output)" -split "`n" | Where-Object { $_ -match 'grant statement on a non-existent' })
        if ($invalid.Count) { $warnings.Add("$($invalid.Count) grant(s) on objects that no longer exist were left out") }
        $about = Read-JsonFile "$partial/dump/@.json"
        if (-not $about.consistent) { throw 'MySQL Shell could not make a consistent dump' }

        $fingerprint = Get-Fingerprint $Config $source -AtPosition
        $objects = @($fingerprint.objects | Where-Object { $object = $_; -not ($broken | Where-Object { $object.StartsWith("view $($_.Name) ") }) })
        $null = Copy-BinaryLog $Config -Always

        $root = (Resolve-Path -LiteralPath $partial).ProviderPath
        $files = @(Get-ChildItem -LiteralPath $partial -Recurse -File | Sort-Object FullName | ForEach-Object {
            [ordered]@{ path = $_.FullName.Substring($root.Length + 1).Replace('\', '/'); bytes = $_.Length; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
        })
        Write-JsonFile "$partial/manifest.json" ([ordered]@{
            format = 2; tool = "$($MyInvocation.MyCommand.Module.Version)"; id = $id; startedUtc = ConvertTo-UtcText $started; finishedUtc = ConvertTo-UtcText (Get-UtcNow)
            seconds = [Math]::Round($timer.Elapsed.TotalSeconds, 1); dataBytes = $dataBytes; backupBytes = [long]($files | ForEach-Object { $_.bytes } | Measure-Object -Sum).Sum
            variables = $variables; startLog = [ordered]@{ file = $about.binlogFile; position = [long]$about.binlogPosition }
            checkpoint = $fingerprint.position; tables = $fingerprint.tables; objects = $objects
            warnings = @($warnings); files = $files
        })
        # The final name appears only when everything above has worked.
        Move-Item -LiteralPath $partial -Destination $final
        Write-BackupLog $Config "Backup $id finished in $([Math]::Round($timer.Elapsed.TotalSeconds)) s"
        foreach ($warning in $warnings) { Write-BackupLog $Config "Warning: $warning" }
        return $id
    } catch {
        Write-BackupLog $Config "Backup FAILED. $($_.Exception.Message)"
        if ($partial -and (Test-Path -LiteralPath $partial)) { Remove-Item -LiteralPath $partial -Recurse -Force }
        throw
    } finally { $lock.Dispose() }
}
