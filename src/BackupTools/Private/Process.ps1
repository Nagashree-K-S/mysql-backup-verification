function Start-Native {
    param([string]$File, [string[]]$Arguments, [string]$WorkingDirectory, [hashtable]$Environment = @{})
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $File
    # A trailing backslash before the closing quote would escape the quote.
    $info.Arguments = ($Arguments | ForEach-Object { if ($_ -match '[\s"]' -or $_ -eq '') { '"' + ($_ -replace '\\$', '\\' -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
    # A login saved with mysql_config_editor overrides every option file, --defaults-file included. It could
    # send commands meant for a temporary server to a live one, so the programs are pointed at a file that does not exist.
    $info.EnvironmentVariables['MYSQL_TEST_LOGIN_FILE'] = Join-Path $script:ModuleRoot 'no-saved-login'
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
