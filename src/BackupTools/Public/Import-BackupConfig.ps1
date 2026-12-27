function Import-BackupConfig {
    <#
    .SYNOPSIS
      Reads and checks config.psd1, and creates the folders inside BackupRoot.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $file = (Resolve-Path -LiteralPath $Path).ProviderPath
    $values = Import-PowerShellDataFile -LiteralPath $file
    $config = [ordered]@{
        SourceConnection = $null; BackupRoot = $null; MySqlBin = $null; ShellBin = $null
        KeepVerified = 7; MaxBackupAgeHours = 26; MaxLogAgeMinutes = 60; MinFreeGB = 5; Threads = 4; Assertions = @()
        SecondCopy = ''; AlertWebhook = ''
    }
    foreach ($key in $values.Keys) {
        if (-not $config.Contains($key)) { throw "Unknown setting '$key' in $file" }
        $config[$key] = $values[$key]
    }
    foreach ($key in 'SourceConnection', 'BackupRoot', 'MySqlBin', 'ShellBin') {
        if (-not $config[$key]) { throw "Setting '$key' is missing in $file" }
        if (-not [IO.Path]::IsPathRooted($config[$key])) { $config[$key] = Join-Path (Split-Path $file) $config[$key] }
        if (-not (Test-Path -LiteralPath $config[$key])) {
            # A restore on a new machine works without the login of the lost server.
            if ($key -eq 'SourceConnection') { continue }
            throw "$key does not exist: $($config[$key])"
        }
        $config[$key] = (Resolve-Path -LiteralPath $config[$key]).ProviderPath
    }
    foreach ($limit in @('KeepVerified', 1), @('Threads', 1), @('MaxBackupAgeHours', 0), @('MaxLogAgeMinutes', 0), @('MinFreeGB', 0)) {
        $value = $config[$limit[0]]
        if ($value -isnot [ValueType] -or $value -is [bool] -or $value -lt $limit[1]) { throw "$($limit[0]) must be a number, at least $($limit[1])" }
    }
    if ($config.SecondCopy) {
        # It may be offline, so it does not have to exist here. The status report tells.
        if (-not [IO.Path]::IsPathRooted($config.SecondCopy)) { $config.SecondCopy = Join-Path (Split-Path $file) $config.SecondCopy }
        $config.SecondCopy = [IO.Path]::GetFullPath($config.SecondCopy).TrimEnd('\')
        $first = $config.BackupRoot.TrimEnd('\') + '\'; $second = $config.SecondCopy + '\'
        if ($first.StartsWith($second, 'OrdinalIgnoreCase') -or $second.StartsWith($first, 'OrdinalIgnoreCase')) { throw 'SecondCopy must be outside BackupRoot, on another disk or computer' }
    }
    if ($config.AlertWebhook -and $config.AlertWebhook -notmatch '^(https://|http://(localhost|127\.0\.0\.1)[:/])') { throw 'AlertWebhook must be an https address' }
    foreach ($assertion in $config.Assertions) {
        foreach ($key in 'Name', 'Sql', 'Expected') { if (-not $assertion.ContainsKey($key)) { throw "Each assertion needs Name, Sql and Expected" } }
    }
    foreach ($folder in 'full', 'binlog', 'log', 'work') {
        $path = Join-Path $config.BackupRoot $folder
        if (-not (Test-Path -LiteralPath $path)) { $null = New-Item -ItemType Directory -Path $path }
    }
    return [pscustomobject]$config
}
