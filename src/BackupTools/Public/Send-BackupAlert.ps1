function Send-BackupAlert {
    <#
    .SYNOPSIS
      Sends problems to the AlertWebhook address, and a message once they are solved.
    .PARAMETER Name
      The job that reports. Each job has its own state, so one cannot declare another healthy.
    #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Name, [string[]]$Problems = @())
    if (-not $Config.AlertWebhook) { return }
    $file = Join-Path $Config.BackupRoot "alert-$Name.json"
    $previous = if (Test-Path -LiteralPath $file) { try { Read-JsonFile $file } catch { $null } } else { $null }
    $text = $Problems -join "`n"
    if ($Problems.Count) {
        # The same problem is sent once a day, not every 15 minutes.
        if ($previous -and $previous.problems -eq $text -and ((Get-UtcNow) - (ConvertFrom-UtcText $previous.sentUtc)).TotalHours -lt 24) { return }
        $message = "MySQL backup on $([Environment]::MachineName) needs attention:`n$text"
    } else {
        if (-not $previous) { return }
        $message = "MySQL backup on $([Environment]::MachineName) is healthy again."
    }
    try {
        # Windows PowerShell does not offer TLS 1.2 by itself on every system.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $body = $script:Utf8.GetBytes((@{ text = $message } | ConvertTo-Json))
        $null = Invoke-RestMethod -Uri $Config.AlertWebhook -Method Post -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 30 -UseBasicParsing
    } catch {
        # Nothing is saved, so the next run tries again. The address is a secret and stays out of the log.
        Write-BackupLog $Config "Warning: the alert could not be sent. $($_.Exception.Message.Replace($Config.AlertWebhook, '(address)'))"
        return
    }
    if ($Problems.Count) { Write-JsonFile $file ([ordered]@{ sentUtc = ConvertTo-UtcText (Get-UtcNow); problems = $text }) }
    else { Remove-Item -LiteralPath $file }
}
