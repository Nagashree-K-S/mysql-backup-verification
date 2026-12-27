function Enter-BackupLock {
    <#
    .SYNOPSIS
      Makes sure only one job of a kind runs. Dispose the returned object to end it.
    #>
    # Windows releases the file if the process dies, so a crash cannot leave a stale lock.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Name, [int]$WaitSeconds = 0)
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ($true) {
        try { return [IO.File]::Open((Join-Path $Config.BackupRoot "$Name.lock"), 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] { if ((Get-Date) -ge $deadline) { throw "Another $Name job is already running" } }
        Start-Sleep -Milliseconds 500
    }
}
