# Backup, verification and recovery functions. Works in Windows PowerShell 5.1
# and PowerShell 7 on Windows.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:SystemSchemas = "'mysql','sys','information_schema','performance_schema'"
$script:SystemAccounts = "'mysql.sys','mysql.session','mysql.infoschema','restore_admin'"

# ---------------------------------------------------------------- basics

function Get-UtcNow { return [DateTime]::UtcNow }
function ConvertTo-UtcText([DateTime]$Time) { return $Time.ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture) }
function ConvertFrom-UtcText {
    param([Parameter(Mandatory)][string]$Text)
    $style = [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    [string[]]$formats = 'yyyy-MM-ddTHH:mm:ssZ', 'yyyy-MM-dd HH:mm:ss', 'yyyy-MM-ddTHH:mm:ss'
    $value = [DateTime]::MinValue
    if (-not [DateTime]::TryParseExact($Text, $formats, [cultureinfo]::InvariantCulture, $style, [ref]$value)) {
        throw "'$Text' is not a UTC time in the form 2026-12-23 18:30:00"
    }
    return $value
}
function Write-TextFile([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $script:Utf8) }
function Read-JsonFile([string]$Path) {
    # The dates stay plain text in every PowerShell version because they are only read through ConvertFrom-UtcText.
    $text = [IO.File]::ReadAllText($Path, $script:Utf8)
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { return $text | ConvertFrom-Json -DateKind String }
    return $text | ConvertFrom-Json
}
function Write-JsonFile([string]$Path, $Value) {
    # Written beside the target, then renamed, so a crash cannot leave half a file.
    Write-TextFile "$Path.tmp" ($Value | ConvertTo-Json -Depth 8)
    Move-Item -LiteralPath "$Path.tmp" -Destination $Path -Force
}
function Write-BackupLog {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Message)
    $line = "$(ConvertTo-UtcText (Get-UtcNow)) $Message"
    Write-Host $line
    $path = Join-Path $Config.BackupRoot "log/$((Get-UtcNow).ToString('yyyy-MM')).log"
    # The other scheduled task may be writing. A log line that cannot be saved must not fail a backup.
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try { [IO.File]::AppendAllText($path, "$line`r`n", $script:Utf8); return }
        catch [IO.IOException] { $reason = $_.Exception.Message; Start-Sleep -Milliseconds 100 }
    }
    Write-Warning "Could not write to ${path}: $reason"
}
function Protect-Path {
    # Only this Windows user, administrators and the system may read it.
    param([Parameter(Mandatory)][string]$Path)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $rights = if (Test-Path -LiteralPath $Path -PathType Container) { '(OI)(CI)F' } else { 'F' }
    $output = & icacls.exe $Path /inheritance:r /grant:r "*${me}:$rights" "*S-1-5-18:$rights" "*S-1-5-32-544:$rights"
    if ($LASTEXITCODE -ne 0) { throw "Could not restrict access to ${Path}: $output" }
}
function New-Secret {
    $bytes = New-Object byte[] 24
    $generator = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $generator.GetBytes($bytes) } finally { $generator.Dispose() }
    return -join ($bytes | ForEach-Object { $_.ToString('x2') })
}
function Get-FreePort {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try { return $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}
function Get-FreeBytes([string]$Path) {
    # DriveInfo cannot read network shares, and gives the wrong disk for one mounted in a folder.
    if (-not ('BackupTools.Disk' -as [type])) {
        Add-Type -Namespace BackupTools -Name Disk -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool GetDiskFreeSpaceEx(string path, out ulong available, out ulong total, out ulong free);'
    }
    $folder = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\') + '\'
    $available = $total = $free = [uint64]0
    if (-not [BackupTools.Disk]::GetDiskFreeSpaceEx($folder, [ref]$available, [ref]$total, [ref]$free)) { throw "Could not read the free disk space of $folder" }
    return [long]$available
}

function Start-Native {
    param([string]$File, [string[]]$Arguments, [string]$WorkingDirectory, [hashtable]$Environment = @{})
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $File
    # A trailing backslash before the closing quote would escape the quote.
    $info.Arguments = ($Arguments | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + ($_ -replace '\\$', '\\' -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
    # A login saved with mysql_config_editor overrides every option file, --defaults-file included. It could
    # send commands meant for a temporary server to a live one, so the programs are pointed at a file that does not exist.
    $info.EnvironmentVariables['MYSQL_TEST_LOGIN_FILE'] = Join-Path $PSScriptRoot 'no-saved-login'
    foreach ($key in $Environment.Keys) { $info.EnvironmentVariables[$key] = $Environment[$key] }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $script:Utf8
    $info.StandardErrorEncoding = $script:Utf8
    return [Diagnostics.Process]::Start($info)
}
function Invoke-Native {
    param([string]$File, [string[]]$Arguments, [string]$InputText = '', [string]$WorkingDirectory, [hashtable]$Environment = @{})
    $process = Start-Native $File $Arguments $WorkingDirectory $Environment
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        try {
            $bytes = $script:Utf8.GetBytes($InputText)
            $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $process.StandardInput.BaseStream.Flush()
            $process.StandardInput.Close()
        } catch [IO.IOException] { Write-Verbose 'The program stopped before reading all its input.' }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $output.Result; Errors = $errors.Result.Trim() }
    } finally { $process.Dispose() }
}
function Get-Tool($Config, [string]$Name) {
    $folder = if ($Name -eq 'mysqlsh') { $Config.ShellBin } else { $Config.MySqlBin }
    $path = Join-Path $folder "$Name.exe"
    if (-not (Test-Path -LiteralPath $path)) { throw "$Name.exe was not found in $folder" }
    return $path
}
function Invoke-Sql {
    # Passwords come from the option file, never from the command line.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Connection, [Parameter(Mandatory)][string]$Sql)
    $result = Invoke-Native (Get-Tool $Config mysql) @("--defaults-file=$Connection", '--batch', '--skip-column-names',
        '--default-character-set=utf8mb4', '--connect-timeout=10') "SET SESSION sql_mode = '';`n$Sql`n"
    if ($result.ExitCode -ne 0) { throw "MySQL error: $($result.Errors)" }
    return @($result.Output -replace "`r", '' -split "`n" | Where-Object { $_ -ne '' })
}
function Format-Name([string]$Name) { return '`' + $Name.Replace('`', '``') + '`' }
function ConvertFrom-BatchText([string]$Text) {
    # mysql --batch writes a tab, newline or backslash inside a value as \t, \n or \\.
    return [regex]::Replace($Text, '\\(.)', { param($match)
        switch -CaseSensitive ($match.Groups[1].Value) { 't' { "`t" } 'n' { "`n" } '0' { "`0" } default { $_ } } })
}
function Get-Value($Object, [string]$Name, $Default = '') {
    # Backups made by an older version of this tool lack the newer fields.
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value } else { return $Default }
}

function Import-BackupConfig {
    param([Parameter(Mandatory)][string]$Path)
    $file = (Resolve-Path -LiteralPath $Path).ProviderPath
    $values = Import-PowerShellDataFile -LiteralPath $file
    $config = [ordered]@{
        SourceConnection = $null; BackupRoot = $null; MySqlBin = $null; ShellBin = $null
        KeepVerified = 7; MaxBackupAgeHours = 26; MaxLogAgeMinutes = 60; MinFreeGB = 5; Threads = 4; Assertions = @()
    }
    foreach ($key in $values.Keys) {
        if (-not $config.Contains($key)) { throw "Unknown setting '$key' in $file" }
        $config[$key] = $values[$key]
    }
    foreach ($key in 'SourceConnection', 'BackupRoot', 'MySqlBin', 'ShellBin') {
        if (-not $config[$key]) { throw "Setting '$key' is missing in $file" }
        if (-not [IO.Path]::IsPathRooted($config[$key])) { $config[$key] = Join-Path (Split-Path $file) $config[$key] }
        if (-not (Test-Path -LiteralPath $config[$key])) { throw "$key does not exist: $($config[$key])" }
        $config[$key] = (Resolve-Path -LiteralPath $config[$key]).ProviderPath
    }
    foreach ($limit in @('KeepVerified', 1), @('Threads', 1), @('MaxBackupAgeHours', 0), @('MaxLogAgeMinutes', 0), @('MinFreeGB', 0)) {
        $value = $config[$limit[0]]
        if ($value -isnot [ValueType] -or $value -is [bool] -or $value -lt $limit[1]) { throw "$($limit[0]) must be a number, at least $($limit[1])" }
    }
    foreach ($assertion in $config.Assertions) {
        foreach ($key in 'Name', 'Sql', 'Expected') { if (-not $assertion.ContainsKey($key)) { throw "Each assertion needs Name, Sql and Expected" } }
    }
    foreach ($folder in 'full', 'binlog', 'log', 'work') {
        $path = Join-Path $config.BackupRoot $folder
        if (-not (Test-Path -LiteralPath $path)) { $null = New-Item -ItemType Directory -Path $path }
    }
    return [pscustomobject]$config
}

function Enter-BackupLock {
    # Windows releases the file if the process dies, so a crash cannot leave a stale lock.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Name, [int]$WaitSeconds = 0)
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ($true) {
        try { return [IO.File]::Open((Join-Path $Config.BackupRoot "$Name.lock"), 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] { if ((Get-Date) -ge $deadline) { throw "Another $Name job is already running" } }
        Start-Sleep -Milliseconds 500
    }
}

# ---------------------------------------------------------------- binary logs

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

function Copy-BinaryLog {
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
        Write-JsonFile $stateFile ([ordered]@{ copiedThroughUtc = ConvertTo-UtcText $now; openFile = $current.File; openPosition = $current.Position })
        if ($gap) { throw 'The source deleted binary logs before they were copied. Take a new full backup now, and increase binlog_expire_logs_seconds or copy more often.' }
        return [pscustomobject]@{ Copied = $missing.Count; CopiedThroughUtc = ConvertTo-UtcText $now }
    } finally { $lock.Dispose() }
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

# ---------------------------------------------------------------- separate servers

function Start-IsolatedServer {
    # Creates an empty server in its own folder and port, reachable from this computer only.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Directory, [string]$ExtraSettings = '', [string]$Admin = 'restore_admin')
    if (Test-Path -LiteralPath $Directory) { throw "$Directory already exists. Choose a new folder." }
    $null = New-Item -ItemType Directory -Path $Directory
    Protect-Path $Directory
    $root = (Resolve-Path -LiteralPath $Directory).ProviderPath.Replace('\', '/')
    $port = Get-FreePort
    $connection = "$root/client.cnf"
    Write-TextFile "$root/my.ini" @"
[mysqld]
datadir=$root/data
port=$port
bind-address=127.0.0.1
mysqlx=OFF
log-error=$root/error.log
pid-file=$root/mysqld.pid
max_allowed_packet=1G
innodb_buffer_pool_size=512M
$ExtraSettings
"@
    $mysqld = Get-Tool $Config mysqld
    $defaults = "--defaults-file=$root/my.ini"
    $created = Invoke-Native $mysqld @($defaults, '--initialize-insecure')
    if ($created.ExitCode -ne 0) { throw "Could not create a server in $root. See $root/error.log" }
    $secret = New-Secret
    Write-TextFile $connection "[client]`nhost=127.0.0.1`nport=$port`nuser=$Admin`npassword=$secret`n"
    # Runs before connections are accepted. root is removed so that the restored root account can take its place.
    # The PROXY grant is needed because every standard root account has it, and only a holder can pass it on.
    Write-TextFile "$root/init.sql" "CREATE USER '$Admin'@'localhost' IDENTIFIED BY '$secret';`nGRANT ALL PRIVILEGES ON *.* TO '$Admin'@'localhost' WITH GRANT OPTION;`nGRANT PROXY ON ''@'' TO '$Admin'@'localhost' WITH GRANT OPTION;`nDROP USER 'root'@'localhost';`n"
    $process = Start-Process -FilePath $mysqld -ArgumentList "`"$defaults`"", "`"--init-file=$root/init.sql`"" -PassThru -WindowStyle Hidden
    $server = [pscustomobject]@{ Directory = $root; Connection = $connection; Port = $port; Process = $process }
    try {
        $deadline = (Get-Date).AddSeconds(90)
        while ($true) {
            try { $null = Invoke-Sql $Config $connection 'SELECT 1'; break } catch {
                if ($process.HasExited) { throw "The server in $root stopped while starting. See $root/error.log" }
                if ((Get-Date) -gt $deadline) { throw "The server in $root did not start in 90 seconds" }
            }
            Start-Sleep -Milliseconds 300
        }
    } catch { Stop-IsolatedServer $Config $server; throw }
    finally { Remove-Item -LiteralPath "$root/init.sql" -ErrorAction SilentlyContinue }
    return $server
}
function Stop-IsolatedServer {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Server, [switch]$RemoveFiles)
    if (-not $Server.Process.HasExited) {
        try { $null = Invoke-Sql $Config $Server.Connection 'SHUTDOWN' } catch { Write-Verbose $_.Exception.Message }
        # Only this process, which we started ourselves.
        if (-not $Server.Process.WaitForExit(60000)) { $Server.Process.Kill(); $Server.Process.WaitForExit() }
    }
    if ($RemoveFiles) { Remove-Item -LiteralPath $Server.Directory -Recurse -Force }
}

function Remove-Leftover($Config) {
    # What a killed job or a power cut left behind. Only called while holding the backup lock, so none of it is in use.
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'work') -Directory | Where-Object Name -Match '^verify-\d{8}T\d{6}Z-[0-9a-f]{6}$') {
        try {
            # The temporary server can outlive the job. Its own login is used, so no other server can be stopped.
            $connection = Join-Path $folder.FullName 'client.cnf'
            $pidFile = Join-Path $folder.FullName 'mysqld.pid'
            if ((Test-Path -LiteralPath $connection) -and (Test-Path -LiteralPath $pidFile)) {
                $process = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile -TotalCount 1)) -ErrorAction SilentlyContinue | Where-Object ProcessName -EQ 'mysqld'
                try { $null = Invoke-Sql $Config $connection 'SHUTDOWN'; if ($process) { $null = $process.WaitForExit(60000) } } catch { Write-Verbose $_.Exception.Message }
            }
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force
            Write-BackupLog $Config "Removed $($folder.Name), left by an interrupted check"
        } catch { Write-BackupLog $Config "Warning: could not remove $($folder.FullName). $($_.Exception.Message)" }
    }
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'full') -Directory | Where-Object Name -Match '^\d{8}T\d{6}Z\.partial$') {
        try { Remove-Item -LiteralPath $folder.FullName -Recurse -Force; Write-BackupLog $Config "Removed $($folder.Name), left by an interrupted backup" }
        catch { Write-BackupLog $Config "Warning: could not remove $($folder.FullName). $($_.Exception.Message)" }
    }
}

# ---------------------------------------------------------------- fingerprint

function Get-Inventory($Config, [string]$Connection) {
    # Definitions are hashed, so a changed procedure or view is noticed as well.
    $s = $script:SystemSchemas
    $a = $script:SystemAccounts
    $global = ('Select Insert Update Delete Create Drop Reload Shutdown Process File Grant References Index Alter Show_db Super Create_tmp_table Lock_tables Execute Repl_slave Repl_client Create_view Show_view Create_routine Alter_routine Create_user Event Trigger Create_tablespace Create_role Drop_role' -split ' ' | ForEach-Object { "${_}_priv" }) -join ', '
    $schema = ('Select Insert Update Delete Create Drop Grant References Index Alter Create_tmp_table Lock_tables Create_view Show_view Create_routine Alter_routine Execute Event Trigger' -split ' ' | ForEach-Object { "${_}_priv" }) -join ', '
    return @(Invoke-Sql $Config $Connection @"
SET SESSION group_concat_max_len = 1000000;
SELECT CONCAT('view ', table_schema, '.', table_name, ' ', MD5(view_definition)) FROM information_schema.views WHERE table_schema NOT IN ($s)
UNION ALL SELECT CONCAT(LOWER(routine_type), ' ', routine_schema, '.', routine_name, ' ', MD5(routine_definition), ' ', definer) FROM information_schema.routines WHERE routine_schema NOT IN ($s)
UNION ALL SELECT CONCAT('trigger ', trigger_schema, '.', trigger_name, ' ', MD5(action_statement), ' ', definer) FROM information_schema.triggers WHERE trigger_schema NOT IN ($s)
UNION ALL SELECT CONCAT('event ', event_schema, '.', event_name, ' ', MD5(event_definition), ' ', definer) FROM information_schema.events WHERE event_schema NOT IN ($s)
    AND NOT (on_completion = 'NOT PRESERVE' AND (event_type = 'ONE TIME' OR ends IS NOT NULL))  -- MySQL deletes these by itself when they expire
UNION ALL SELECT CONCAT('index ', table_schema, '.', table_name, '.', index_name, ' ', GROUP_CONCAT(COALESCE(column_name, expression) ORDER BY seq_in_index))
    FROM information_schema.statistics WHERE table_schema NOT IN ($s) GROUP BY table_schema, table_name, index_name
UNION ALL SELECT CONCAT('foreign key ', constraint_schema, '.', table_name, '.', constraint_name) FROM information_schema.referential_constraints WHERE constraint_schema NOT IN ($s)
UNION ALL SELECT CONCAT('account ', user, '@', host) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('columns ', table_schema, '.', table_name, ' ', MD5(GROUP_CONCAT(CONCAT_WS('|', column_name,
        REGEXP_REPLACE(column_type, '^((tiny|small|medium|big)?int|year)[(][0-9]+[)]', '`$1'),  -- a display width from an old version is not kept
        is_nullable, COALESCE(column_default, '-'), extra, COALESCE(collation_name, '-')) ORDER BY ordinal_position SEPARATOR ',')))
    FROM information_schema.columns JOIN information_schema.tables USING (table_schema, table_name)
    WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ($s) GROUP BY table_schema, table_name
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' login ', MD5(CONCAT_WS('|', plugin, authentication_string, account_locked))) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' global ', MD5(CONCAT_WS('|', $global, COALESCE(user_attributes->>'$.Restrictions', '-')))) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' ', priv, ' ', with_grant_option) FROM mysql.global_grants WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' on ', db, ' ', MD5(CONCAT_WS('|', $schema))) FROM mysql.db WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', p.db, '.', p.table_name, ' ', p.table_priv, ' ', p.column_priv) FROM mysql.tables_priv p
    JOIN information_schema.tables t ON t.table_schema = p.db AND t.table_name = p.table_name WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', p.db, '.', p.table_name, '.', p.column_name, ' ', p.column_priv) FROM mysql.columns_priv p
    JOIN information_schema.columns c ON c.table_schema = p.db AND c.table_name = p.table_name AND c.column_name = p.column_name WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', LOWER(p.routine_type), ' ', p.db, '.', p.routine_name, ' ', p.proc_priv) FROM mysql.procs_priv p
    JOIN information_schema.routines r ON r.routine_schema = p.db AND r.routine_name = p.routine_name AND r.routine_type = p.routine_type WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', to_user, '@', to_host, ' role ', from_user, '@', from_host, ' ', with_admin_option) FROM mysql.role_edges
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' default role ', default_role_user, '@', default_role_host) FROM mysql.default_roles
ORDER BY 1
"@)
}

function Get-TextComparedTable($Config, [string]$Connection) {
    # Two types never survive a text dump byte for byte, with mysqldump or MySQL Shell, so
    # CHECKSUM TABLE cannot match and these tables are compared by the text of each value:
    #   FLOAT keeps only about six digits.
    #   JSON holds dates and decimals in a typed form that returns as a string or a double.
    $sql = @'
SELECT CONCAT_WS('|::|', table_schema, table_name, data_type, column_name, (table_schema, table_name) IN (SELECT table_schema, table_name FROM information_schema.statistics WHERE index_name = 'PRIMARY'))
FROM information_schema.columns JOIN information_schema.tables USING (table_schema, table_name)
WHERE table_type = 'BASE TABLE' AND table_schema NOT IN (SYSTEM_SCHEMAS)
  AND (table_schema, table_name) IN (SELECT table_schema, table_name FROM information_schema.columns WHERE data_type IN ('float', 'json'))
ORDER BY table_schema, table_name, ordinal_position
'@
    $tables = @{}
    foreach ($row in @(Invoke-Sql $Config $Connection $sql.Replace('SYSTEM_SCHEMAS', $script:SystemSchemas))) {
        $schema, $table, $type, $column, $keyed = $row -split '\|::\|' | ForEach-Object { ConvertFrom-BatchText $_ }
        $name = "$(Format-Name $schema).$(Format-Name $table)"
        if (-not $tables.ContainsKey($name)) { $tables[$name] = [pscustomobject]@{ Columns = @(); Values = @(); Sql = ''; HasKey = $keyed -eq '1' } }
        $quoted = Format-Name $column
        if ($type -eq 'float') { $tables[$name].Columns += $column }
        $tables[$name].Values += if ($type -in 'float', 'double', 'decimal') { "COALESCE(CAST($quoted AS CHAR), '-')" }
            # Reading the text back as JSON gives both sides the same types.
            elseif ($type -eq 'json') { "COALESCE(SHA2(CAST(CAST($quoted AS CHAR) AS JSON), 256), '-')" }
            else { "COALESCE(SHA2($quoted, 256), '-')" }
    }
    foreach ($name in $tables.Keys) {
        # Each row becomes a 60-bit number. Adding them does not depend on row order, and the sum is exact.
        $tables[$name].Sql = "SELECT COALESCE(SUM(CAST(CONV(LEFT(SHA2(CONCAT_WS(',', $($tables[$name].Values -join ', ')), 256), 15), 16, 10) AS UNSIGNED)), 0) FROM $name"
    }
    return $tables
}

function Get-Fingerprint {
    # Row counts and checksums of every table, all from one moment. With -AtPosition
    # it also returns the binary log position of that moment.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Connection, [switch]$AtPosition)
    $listSql = "SELECT CONCAT(table_schema, CHAR(9), table_name) FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ($($script:SystemSchemas)) ORDER BY table_schema, table_name;"
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $list = @(Invoke-Sql $Config $Connection $listSql.Replace('CHAR(9)', "'|::|'"))
        $names = @($list | ForEach-Object { $parts = @($_ -split '\|::\|' | ForEach-Object { ConvertFrom-BatchText $_ }); "$(Format-Name $parts[0]).$(Format-Name $parts[1])" })
        $before = Get-Inventory $Config $Connection
        $sql = New-Object Text.StringBuilder
        if ($AtPosition) {
            $status = (Get-LogPosition $Config $Connection).Statement
            # A short global lock ties the snapshot to a position. Giving up after 30 s
            # stops one long query from making every writer wait behind this lock.
            $null = $sql.AppendLine("SET SESSION lock_wait_timeout = 30; FLUSH TABLES WITH READ LOCK; START TRANSACTION WITH CONSISTENT SNAPSHOT; $status; UNLOCK TABLES;")
        }
        $byText = Get-TextComparedTable $Config $Connection
        foreach ($name in $names) {
            $checksum = if ($byText.ContainsKey($name)) { $byText[$name].Sql } else { "CHECKSUM TABLE $name" }
            $null = $sql.AppendLine("$checksum; SELECT COUNT(*) FROM $name;")
        }
        $null = $sql.AppendLine('COMMIT;')
        $lines = @(Invoke-Sql $Config $Connection $sql.ToString())
        $offset = [int][bool]$AtPosition
        $inventory = Get-Inventory $Config $Connection
        $tables = @(for ($i = 0; $i -lt $names.Count; $i++) {
            [pscustomobject]@{ name = $names[$i]; checksum = $lines[$offset + 2 * $i].Split("`t")[-1]; rows = [long]$lines[$offset + 2 * $i + 1] }
        })
        $changed = Compare-Object $list @(Invoke-Sql $Config $Connection $listSql.Replace('CHAR(9)', "'|::|'")) -SyncWindow 0
        # The snapshot does not cover definitions and accounts. The same list before and after means it fits the snapshot.
        if (-not $changed) { $changed = Compare-Object $before $inventory }
        if (-not $changed -and -not ($tables | Where-Object checksum -EQ 'NULL')) {
            $position = if ($AtPosition) { $f = $lines[0].Split("`t"); [pscustomobject]@{ file = $f[0]; position = [long]$f[1] } }
            return [pscustomobject]@{ position = $position; tables = $tables; objects = $inventory }
        }
    }
    throw 'Tables, accounts or other definitions were being changed during three attempts to record checksums. Run the backup when no deployment is active.'
}

function Compare-Fingerprint($Expected, $Actual) {
    $problems = New-Object Collections.Generic.List[string]
    $found = @{}
    foreach ($table in @($Actual.tables)) { $found[$table.name] = $table }
    foreach ($table in @($Expected.tables)) {
        $other = $found[$table.name]
        if (-not $other) { $problems.Add("Table $($table.name) is missing"); continue }
        $found.Remove($table.name)
        if ([long]$table.rows -ne $other.rows) { $problems.Add("Table $($table.name) has $($other.rows) rows instead of $($table.rows)") }
        elseif ("$($table.checksum)" -ne "$($other.checksum)") { $problems.Add("Table $($table.name) has different contents") }
    }
    foreach ($name in $found.Keys) { $problems.Add("Table $name was not in the source") }
    $objects = @($Actual.objects)
    # Backups in the first format did not record columns and grants.
    if ($Expected.format -lt 2) { $objects = @($objects -notmatch '^(columns|grants) ') }
    foreach ($difference in @(Compare-Object @($Expected.objects) $objects)) {
        $text = if ($difference.SideIndicator -eq '<=') { 'Missing or different' } else { 'Unexpected' }
        $problems.Add("${text}: $($difference.InputObject)")
    }
    return @($problems)
}

# ---------------------------------------------------------------- backup

function Get-BackupList {
    # Finished backups, oldest first. A folder without a readable manifest is not a backup.
    param([Parameter(Mandatory)]$Config)
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'full') -Directory | Where-Object Name -Match '^\d{8}T\d{6}Z$' | Sort-Object Name) {
        try { $manifest = Read-JsonFile (Join-Path $folder.FullName 'manifest.json') } catch { continue }
        $check = $null
        $file = Join-Path $folder.FullName 'verification.json'
        if (Test-Path -LiteralPath $file) { try { $check = Read-JsonFile $file } catch { $check = $null } }
        [pscustomobject]@{ Id = $folder.Name; Path = $folder.FullName; Manifest = $manifest; Verification = $check; Verified = [bool]($check -and $check.passed) }
    }
}

function Get-BrokenView($Config, [string]$Connection) {
    # Views on tables or columns that no longer exist. MySQL keeps them, but refuses to create them again.
    # It marks a view the same way when only its definer is missing. Such a view can be restored.
    return @(Invoke-Sql $Config $Connection @"
SELECT CONCAT_WS('|::|', v.table_schema, v.table_name, v.definer, v.view_definition) FROM information_schema.views v JOIN information_schema.tables t USING (table_schema, table_name)
WHERE t.table_schema NOT IN ($($script:SystemSchemas)) AND t.table_comment LIKE '%references invalid table%'
  AND (v.definer IN (SELECT CONCAT(user, '@', host) FROM mysql.user)
    OR EXISTS (SELECT 1 FROM information_schema.view_table_usage u LEFT JOIN information_schema.tables x ON x.table_schema = u.table_schema AND x.table_name = u.table_name
               WHERE u.view_schema = v.table_schema AND u.view_name = v.table_name AND x.table_name IS NULL))
"@ | ForEach-Object {
        $schema, $name, $definer, $definition = $_ -split '\|::\|', 4 | ForEach-Object { ConvertFrom-BatchText $_ }
        [pscustomobject]@{ Name = "$schema.$name"; Quoted = "$(Format-Name $schema).$(Format-Name $name)"; Definer = $definer; Definition = $definition }
    })
}

function New-FullBackup {
    param([Parameter(Mandatory)]$Config)
    $lock = Enter-BackupLock $Config 'backup'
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
        $free = Get-FreeBytes $Config.BackupRoot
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
            format = 2; id = $id; startedUtc = ConvertTo-UtcText $started; finishedUtc = ConvertTo-UtcText (Get-UtcNow)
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

# ---------------------------------------------------------------- restore and verification

function Test-BackupFile($Backup) {
    $problems = New-Object Collections.Generic.List[string]
    foreach ($file in $Backup.Manifest.files) {
        $path = Join-Path $Backup.Path $file.path
        if (-not (Test-Path -LiteralPath $path)) { $problems.Add("File $($file.path) is missing") }
        elseif ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.sha256) { $problems.Add("File $($file.path) is damaged") }
    }
    return @($problems)
}

function Restore-FullBackup {
    # Loads a backup into a new isolated server and returns the running server.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Backup, [Parameter(Mandatory)][string]$Directory)
    $v = $Backup.Manifest.variables
    $mine = (Invoke-Native (Get-Tool $Config mysqld) @('--version')).Output
    if ($mine -notmatch 'Ver (\d+\.\d+)\.' -or $v.version -notlike "$($Matches[1]).*") { throw "The backup is from MySQL $($v.version), but MySqlBin is: $($mine.Trim())" }
    $parent = Split-Path $Directory
    $null = New-Item -ItemType Directory -Force -Path $parent
    $needed = 2 * [long]$Backup.Manifest.dataBytes + 1GB
    $free = Get-FreeBytes $parent
    if ($free -lt $needed) { throw ('Not enough disk space to restore: {0:N1} GB free, {1:N1} GB needed' -f ($free / 1GB), ($needed / 1GB)) }

    # Events stay off: a restored copy must not start changing data or sending work.
    $server = Start-IsolatedServer $Config $Directory @"
event_scheduler=OFF
skip-log-bin
local_infile=ON
lower_case_table_names=$($v.lower_case_table_names)
character-set-server=$($v.character_set_server)
collation-server=$($v.collation_server)
sql_mode=$($v.sql_mode)
innodb_page_size=$(Get-Value $v 'innodb_page_size' 16384)
partial_revokes=$(Get-Value $v 'partial_revokes' 'OFF')
$(if ((Get-Value $v 'native_password' '0') -ne '0') { 'loose-mysql_native_password=ON' })
"@
    try {
        $dump = (Join-Path $Backup.Path 'dump').Replace('\', '/') | ConvertTo-Json
        # No progress file: it would be written into the backup and change it.
        $script = "util.loadDump($dump, {threads: $([int]$Config.Threads), loadUsers: true, progressFile: '', showProgress: false})"
        $load = Invoke-Native (Get-Tool $Config mysqlsh) @("--defaults-file=$($server.Connection)", '--js') $script $null @{ MYSQLSH_USER_CONFIG_HOME = $server.Directory }
        if ($load.ExitCode -ne 0) {
            throw "Loading the dump failed: $((@("$($load.Errors)`n$($load.Output)" -split "`n" | Where-Object { $_ -match 'ERROR|Util\.' } | Select-Object -Last 3) -join ' ').Trim())"
        }
        return $server
    } catch { Stop-IsolatedServer $Config $server -RemoveFiles; throw }
}

function Test-FullBackup {
    # Restores a backup, rolls it forward to its checkpoint, and compares it with the source.
    param([Parameter(Mandatory)]$Config, [string]$Id)
    $lock = Enter-BackupLock $Config 'backup'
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

function Restore-ToPoint {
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

function Find-LogEvent {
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

# ---------------------------------------------------------------- retention and report

function Remove-OldBackup {
    # Keeps the newest verified backups and everything newer than the oldest of them.
    param([Parameter(Mandatory)]$Config)
    $lock = Enter-BackupLock $Config 'backup'
    $logs = $null
    try {
        $logs = Enter-BackupLock $Config 'logs' 60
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

function Get-BackupStatus {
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
    if ((Get-FreeBytes $Config.BackupRoot) -lt $Config.MinFreeGB * 1GB) { $problems.Add("Less than $($Config.MinFreeGB) GB of disk space is free") }
    return [pscustomobject]@{ Healthy = $problems.Count -eq 0; Problems = @($problems); RecoverableToUtc = $reached; Backups = $backups }
}

function Write-BackupReport {
    param([Parameter(Mandatory)]$Config)
    $status = Get-BackupStatus $Config
    function Protect-Html($Text) { return [Net.WebUtility]::HtmlEncode("$Text") }
    $rows = foreach ($backup in @($status.Backups | Sort-Object Id -Descending)) {
        $m = $backup.Manifest; $check = $backup.Verification
        $result = if (-not $check) { '<td>Not checked</td>' } elseif ($check.passed) { '<td class="ok">Passed</td>' } else { '<td class="bad">Failed</td>' }
        $notes = @($m.warnings) + @(if ($check) { $check.problems }) | Where-Object { $_ }
        '<tr><td>{0}</td><td>{1}</td><td>{2:N1} MB</td><td>{3} s</td>{4}<td>{5}</td><td>{6}</td></tr>' -f (Protect-Html $m.startedUtc), (Protect-Html $m.variables.version),
            ($m.backupBytes / 1MB), $m.seconds, $result, $(if ($check -and $check.restoreSeconds) { "$($check.restoreSeconds) s" } else { '-' }), (Protect-Html ($notes -join '; '))
    }
    $summary = if ($status.Healthy) { '<p class="ok"><strong>Healthy.</strong> The newest backup was restored and matched the source.</p>' }
        else { '<div class="bad"><strong>Needs attention</strong><ul>' + (($status.Problems | ForEach-Object { "<li>$(Protect-Html $_)</li>" }) -join '') + '</ul></div>' }
    $path = Join-Path $Config.BackupRoot 'report.html'
    Write-TextFile $path @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>MySQL backup report</title><style>
body{font:15px/1.5 system-ui,sans-serif;margin:2rem auto;max-width:1100px;padding:0 1rem;color:#1c2430;background:#fff}
table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:.5rem .7rem;border-bottom:1px solid #d9dee5;vertical-align:top}
.ok{color:#17663a}.bad{color:#a32020}
</style></head><body>
<h1>MySQL backup report</h1>
<p>Created $(ConvertTo-UtcText (Get-UtcNow)). All times are UTC.</p>
$summary
<p>Changes can be recovered up to: <strong>$(if ($status.RecoverableToUtc) { Protect-Html $status.RecoverableToUtc } else { 'unknown' })</strong></p>
<table><thead><tr><th>Backup</th><th>MySQL</th><th>Size</th><th>Backup time</th><th>Restore test</th><th>Restore time</th><th>Notes</th></tr></thead>
<tbody>$($rows -join "`n")</tbody></table>
</body></html>
"@
    return $status
}

Export-ModuleMember -Function Import-BackupConfig, New-FullBackup, Test-FullBackup, Copy-BinaryLog, Restore-ToPoint, Find-LogEvent, Remove-OldBackup,
    Get-BackupStatus, Write-BackupReport, Write-BackupLog, Get-BackupList, Start-IsolatedServer, Stop-IsolatedServer, Invoke-Sql, New-Secret, Protect-Path, Enter-BackupLock
