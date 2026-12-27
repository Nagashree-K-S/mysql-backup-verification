function Stop-IsolatedServer {
    <#
    .SYNOPSIS
      Stops a server made by Start-IsolatedServer and, with -RemoveFiles, deletes it.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Server, [switch]$RemoveFiles)
    if (-not $Server.Process.HasExited) {
        try { $null = Invoke-Sql $Config $Server.Connection 'SHUTDOWN' } catch { Write-Verbose $_.Exception.Message }
        # Only this process, which we started ourselves.
        if (-not $Server.Process.WaitForExit(60000)) { $Server.Process.Kill(); $Server.Process.WaitForExit() }
    }
    if ($RemoveFiles) { Remove-Item -LiteralPath $Server.Directory -Recurse -Force }
}
