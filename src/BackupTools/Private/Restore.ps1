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
    $free = Get-FreeSpace $parent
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
