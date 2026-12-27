function Get-BackupList {
    <#
    .SYNOPSIS
      Lists the finished backups, oldest first, with their manifest and check result.
    #>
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
