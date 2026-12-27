function Start-IsolatedServer {
    <#
    .SYNOPSIS
      Creates and starts an empty MySQL server in its own folder, for this computer only.
    #>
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
