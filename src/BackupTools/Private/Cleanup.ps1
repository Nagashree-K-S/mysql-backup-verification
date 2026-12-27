function Remove-Leftover($Config) {
    # What a killed job or a power cut left behind. Only called while holding the backup lock, so none of it is in use.
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'work') -Directory | Where-Object Name -Match '^verify-\d{8}T\d{6}Z-[0-9a-f]{6}$') {
        try {
            # The temporary server can outlive the job. Its own login is used, so no other server can be stopped.
            $connection = Join-Path $folder.FullName 'client.cnf'
            $pidFile = Join-Path $folder.FullName 'mysqld.pid'
            if ((Test-Path -LiteralPath $connection) -and (Test-Path -LiteralPath $pidFile)) {
                $process = Get-Process -Id ([int](Get-Content -LiteralPath $pidFile -TotalCount 1)) -ErrorAction SilentlyContinue | Where-Object ProcessName -EQ 'mysqld'
                try { $null = Invoke-Sql $Config $connection 'SHUTDOWN'; if ($process) { $null = $process.WaitForExit(60000) } } catch { Write-Verbose $_.Exception.Message }
            }
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force
            Write-BackupLog $Config "Removed $($folder.Name), left by an interrupted check"
        } catch { Write-BackupLog $Config "Warning: could not remove $($folder.FullName). $($_.Exception.Message)" }
    }
    foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $Config.BackupRoot 'full') -Directory | Where-Object Name -Match '^\d{8}T\d{6}Z\.partial$') {
        try { Remove-Item -LiteralPath $folder.FullName -Recurse -Force; Write-BackupLog $Config "Removed $($folder.Name), left by an interrupted backup" }
        catch { Write-BackupLog $Config "Warning: could not remove $($folder.FullName). $($_.Exception.Message)" }
    }
}
