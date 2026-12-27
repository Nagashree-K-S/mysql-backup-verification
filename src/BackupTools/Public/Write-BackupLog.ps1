function Write-BackupLog {
    <#
    .SYNOPSIS
      Writes a line to the monthly log file and the console.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Message)
    $line = "$(ConvertTo-UtcText (Get-UtcNow)) $Message"
    Write-Host $line
    $path = Join-Path $Config.BackupRoot "log/$((Get-UtcNow).ToString('yyyy-MM')).log"
    # The other scheduled task may be writing. A log line that cannot be saved must not fail a backup.
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try { [IO.File]::AppendAllText($path, "$line`r`n", $script:Utf8); return }
        catch [IO.IOException] { $reason = $_.Exception.Message; Start-Sleep -Milliseconds 100 }
    }
    Write-Warning "Could not write to ${path}: $reason"
}
