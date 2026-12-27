# Configuration

`Initialize-Backup.ps1` writes `config.psd1`. [config.example.psd1](../config.example.psd1) shows its form. Unknown settings and impossible values are refused.

| Setting | Default | Meaning |
|---|---|---|
| `SourceConnection` | required | MySQL option file with host, port, user and password of the backup account |
| `BackupRoot` | required | Folder for backups, logs and reports. Use another disk than the database |
| `MySqlBin`, `ShellBin` | required | Program folders of MySQL Server and MySQL Shell, of the same series as the source |
| `KeepVerified` | 7 | How many verified backups to keep. Nothing is deleted before that many have passed |
| `MaxBackupAgeHours` | 26 | Report a problem when the newest verified backup is older |
| `MaxLogAgeMinutes` | 60 | Report a problem when binary logs were last copied longer ago |
| `MinFreeGB` | 5 | Free space that must remain on the disk |
| `Threads` | 4 | Threads for dump and load |
| `SecondCopy` | none | Folder on another disk, or a network share, for verified backups and logs |
| `AlertWebhook` | none | `https` address that receives problems as `{"text": "..."}` |
| `Assertions` | none | Your own checks, run on every restored copy |

## Second copy

Only verified backups are copied. Every file is read back and compared. The second copy follows the same retention rule, but it is not a mirror: an empty or damaged first folder does not delete anything from it.

- If the folder does not exist, it is created and only you, administrators and the system can read it. **The permissions of an existing folder are not changed**, so check them: the files contain all data and password hashes.
- The login of the source is not copied.
- Use the folder for one `BackupRoot` only.

## Alerts

An alert is sent when a problem appears or changes, once a day while it lasts, and when it is solved. The daily job and the log job report separately.

Alerts cannot tell you that the computer is off. For that, let a monitoring system run the health check:

```powershell
powershell -ExecutionPolicy Bypass -File Get-BackupHealth.ps1 -Json
```

| Exit code | Meaning |
|---|---|
| 0 | Healthy |
| 1 | Attention needed |
| 2 | The state could not be read, for example because the disk is missing |

`status.json` in the backup folder has the same facts, written after every daily job. Check its `checkedUtc` as well as `healthy`.

## Assertions

```powershell
Assertions = @(
    @{ Name = 'Wallets match the ledger'; Sql = 'SELECT COUNT(*) FROM shop.v_mismatches'; Expected = '0' }
)
```

## Files in the backup folder

| Path | Content |
|---|---|
| `full/<time>/` | One backup: `dump`, `manifest.json` with checksums, `verification.json` with the result |
| `binlog/<server>/` | Archived binary logs |
| `binlog/<server>-reset-<time>/` | Logs from before the source restarted them, kept while a backup needs them |
| `log/` | One log file a month, kept for a year |
| `report.html`, `status.json` | The newest state |
