@{
    RootModule           = 'BackupTools.psm1'
    ModuleVersion        = '1.0.0'
    GUID                 = 'b0a7f1c6-6b0e-4d0b-9a55-3f1d2c8e7a41'
    Author               = 'Nagashree K S'
    Copyright            = '(c) 2026 Nagashree K S. MIT License.'
    Description          = 'Backs up MySQL, restores every backup to a separate server and compares it with the source.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @(
        'Copy-BinaryLog', 'Enter-BackupLock', 'Find-LogEvent', 'Get-BackupList', 'Get-BackupStatus', 'Import-BackupConfig',
        'Invoke-Sql', 'New-FullBackup', 'New-Secret', 'Protect-Path', 'Remove-OldBackup', 'Restore-ToPoint', 'Send-BackupAlert',
        'Start-IsolatedServer', 'Stop-IsolatedServer', 'Sync-SecondCopy', 'Test-BackupRunning', 'Test-FullBackup',
        'Write-BackupLog', 'Write-BackupReport'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{ PSData = @{
        Tags       = @('MySQL', 'Backup', 'Restore', 'Windows')
        LicenseUri = 'https://github.com/Nagashree-K-S/mysql-backup-verification/blob/main/LICENSE'
        ProjectUri = 'https://github.com/Nagashree-K-S/mysql-backup-verification'
    } }
}
