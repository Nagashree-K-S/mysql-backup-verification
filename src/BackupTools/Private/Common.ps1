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

function Get-Value($Object, [string]$Name, $Default = '') {
    # Backups made by an older version of this tool lack the newer fields.
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value } else { return $Default }
}

function Get-FreePort {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try { return $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}

function Get-FreeSpace([string]$Path) {
    # DriveInfo cannot read network shares, and gives the wrong disk for one mounted in a folder.
    if (-not ('BackupTools.Disk' -as [type])) {
        Add-Type -Namespace BackupTools -Name Disk -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool GetDiskFreeSpaceEx(string path, out ulong available, out ulong total, out ulong free);'
    }
    $folder = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\') + '\'
    $available = $total = $free = [uint64]0
    if (-not [BackupTools.Disk]::GetDiskFreeSpaceEx($folder, [ref]$available, [ref]$total, [ref]$free)) { throw "Could not read the free disk space of $folder" }
    return [long]$available
}
