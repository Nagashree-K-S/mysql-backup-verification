function Get-SecondCopyConfig($Config) {
    # The second copy has the same layout as the backup folder, so every function works on it.
    $copy = $Config.PSObject.Copy()
    $copy.BackupRoot = $Config.SecondCopy
    $copy.SecondCopy = ''
    return $copy
}

function Get-ArchiveId([string]$Archive) {
    # A folder of logs keeps its id when it is renamed after a restart of the logs.
    $file = Join-Path $Archive 'state.json'
    if (-not (Test-Path -LiteralPath $file)) { return '' }
    return Get-Value (Read-JsonFile $file) 'archiveId'
}

function Copy-Checked([string]$From, [string]$To) {
    # The final name appears only when the copy has been read back and matches.
    Copy-Item -LiteralPath $From -Destination "$To.tmp" -Force
    if ((Get-FileHash -LiteralPath $From -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath "$To.tmp" -Algorithm SHA256).Hash) { throw "The second copy of $From is damaged" }
    Move-Item -LiteralPath "$To.tmp" -Destination $To -Force
}

function Copy-LogArchive($Config, $Target) {
    $there = @{}
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Target.BackupRoot 'binlog') -Directory) {
        $id = Get-ArchiveId $folder.FullName
        if ($id) { $there[$id] = $folder.FullName }
    }
    # Descending order puts <uuid>-reset-<time> before <uuid>, so the old folder is renamed before the new one needs its name.
    foreach ($archive in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'binlog') -Directory | Sort-Object Name -Descending) {
        $id = Get-ArchiveId $archive.FullName
        if (-not $id) {
            # From a version of this tool without ids. The log copy adds one to the current folder, but no longer
            # writes to a folder that was set aside, so that one gets its id here.
            if ($archive.Name -notlike '*-reset-*') { continue }
            $id = [guid]::NewGuid().ToString()
            $file = Join-Path $archive.FullName 'state.json'
            $reached = if (Test-Path -LiteralPath $file) { (Read-JsonFile $file).copiedThroughUtc } else { $null }
            Write-JsonFile $file ([ordered]@{ archiveId = $id; copiedThroughUtc = $reached })
        }
        # Read first and written last, so the copy never claims more than it holds.
        $state = [IO.File]::ReadAllText((Join-Path $archive.FullName 'state.json'), $script:Utf8)
        $folder = Join-Path $Target.BackupRoot "binlog/$($archive.Name)"
        if ($there.ContainsKey($id) -and (Split-Path $there[$id] -Leaf) -ne $archive.Name) { Move-Item -LiteralPath $there[$id] -Destination $folder }
        elseif (-not $there.ContainsKey($id) -and (Test-Path -LiteralPath $folder)) { throw "$folder holds other binary logs. Is this second copy used by another backup folder?" }
        $null = New-Item -ItemType Directory -Force -Path $folder
        # Written at once, so that an interrupted first copy is recognised as this archive next time.
        if (-not $there.ContainsKey($id)) { Write-JsonFile (Join-Path $folder 'state.json') ([ordered]@{ archiveId = $id; copiedThroughUtc = $null }) }
        foreach ($log in Get-ChildItem -LiteralPath $archive.FullName -File | Where-Object Name -Match '\.\d{6,}$' | Sort-Object Name) {
            $copy = Join-Path $folder $log.Name
            if (Test-Path -LiteralPath $copy) { continue }
            # Retention may delete an old log while this runs.
            try { Copy-Checked $log.FullName $copy } catch { if (Test-Path -LiteralPath $log.FullName) { throw } }
        }
        Write-TextFile (Join-Path $folder 'state.json.tmp') $state
        Move-Item -LiteralPath (Join-Path $folder 'state.json.tmp') -Destination (Join-Path $folder 'state.json') -Force
    }
}

function Get-SecondCopyProblem($Config, $Newest) {
    # What the status report says about the second copy.
    if (-not (Test-Path -LiteralPath $Config.SecondCopy -PathType Container)) { return "The second copy in $($Config.SecondCopy) cannot be reached" }
    $target = Get-SecondCopyConfig $Config
    if (-not $Newest) { return }
    if (-not (Test-Path -LiteralPath (Join-Path $target.BackupRoot "full/$($Newest.Id)/manifest.json"))) { return "Backup $($Newest.Id) is not in the second copy" }
    $state = Join-Path (Get-ArchiveFolder $target $Newest.Manifest) 'state.json'
    $reached = if (Test-Path -LiteralPath $state) { (Read-JsonFile $state).copiedThroughUtc } else { $null }
    if (-not $reached) { return 'The second copy has no binary logs' }
    if (((Get-UtcNow) - (ConvertFrom-UtcText $reached)).TotalMinutes -gt $Config.MaxLogAgeMinutes) { return "The binary logs in the second copy end at $reached" }
}
