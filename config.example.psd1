# Copy to config.psd1, or let Initialize-Backup.ps1 write it.
@{
    # Option file with host, port, user and password. Only you should be able to read it.
    SourceConnection  = 'D:\MySqlBackup\source.cnf'
    # Use a different physical disk from the database.
    BackupRoot        = 'D:\MySqlBackup'
    MySqlBin          = 'C:\Program Files\MySQL\MySQL Server 8.0\bin'
    ShellBin          = 'C:\Program Files\MySQL\MySQL Shell 8.0\bin'

    KeepVerified      = 7      # backups that passed verification
    MaxBackupAgeHours = 26     # the report warns when the newest good backup is older
    MaxLogAgeMinutes  = 60
    MinFreeGB         = 5
    Threads           = 4

    # A folder on another disk or a network share for a second copy of verified backups and logs. '' for none.
    SecondCopy        = ''
    # An https address that accepts {"text": "..."}, such as an incoming webhook of Slack, Mattermost
    # or Google Chat. Anyone who knows the address can post to it, so keep this file private. '' for none.
    AlertWebhook      = ''

    # Your own checks, run on every restored copy.
    Assertions = @(
        # @{ Name = 'Wallets match the ledger'; Sql = 'SELECT COUNT(*) FROM canteen.v_wallet_mismatches'; Expected = '0' }
    )
}
