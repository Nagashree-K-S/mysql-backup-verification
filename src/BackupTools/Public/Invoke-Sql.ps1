function Invoke-Sql {
    <#
    .SYNOPSIS
      Runs SQL with the mysql client and returns one string for each row.
    .PARAMETER Connection
      Option file with host, port, user and password.
    #>
    # Passwords come from the option file, never from the command line.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Connection, [Parameter(Mandatory)][string]$Sql)
    $result = Invoke-Native (Get-Tool $Config mysql) @("--defaults-file=$Connection", '--batch', '--skip-column-names',
        '--default-character-set=utf8mb4', '--connect-timeout=10') "SET SESSION sql_mode = '';`n$Sql`n"
    if ($result.ExitCode -ne 0) { throw "MySQL error: $($result.Errors)" }
    return @($result.Output -replace "`r", '' -split "`n" | Where-Object { $_ -ne '' })
}
