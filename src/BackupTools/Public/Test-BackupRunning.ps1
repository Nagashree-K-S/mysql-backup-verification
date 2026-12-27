function Test-BackupRunning {
    <#
    .SYNOPSIS
      Tells whether a backup or check is running now.
    #>
    # A backup or check holds this lock while it works. Its unfinished state is not a problem to report.
    param([Parameter(Mandatory)]$Config)
    try { (Enter-BackupLock $Config 'backup').Dispose(); return $false } catch { return $true }
}
