# MySQL backup verification

[![CI](https://github.com/Nagashree-K-S/mysql-backup-verification/actions/workflows/ci.yml/badge.svg)](https://github.com/Nagashree-K-S/mysql-backup-verification/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A backup is only useful if it can be restored. This tool for Windows backs up MySQL, **restores every backup to a separate server, and compares it with the source**. It can also rebuild the database as it was just before an accident.

- **Proven backups:** contents, definitions, accounts and permissions are compared after a real restore.
- **Point-in-time recovery** to a second or to an exact position in the binary log.
- **A second copy** on another disk or a network share, read back after copying.
- **Alerts** to Slack, Mattermost or Google Chat, and a health check for monitoring systems.
- **Least privilege:** the backup account can read but not change data, and no password appears on a command line or in a log.

It has been tested with generated data on MySQL 8.0 and 8.4. Try it on a copy of your own system before you rely on it.

## How a backup is proven

```mermaid
flowchart LR
    source[(Source)] -->|1. dump| dump[Backup files]
    source -->|2. checksums at an exact log position| manifest[Manifest]
    source -->|3. copy| logs[Binary logs]
    dump -->|4. load| copy[(Temporary server)]
    logs -->|5. replay to that position| copy
    copy -->|6. compare| manifest
```

The checksums are taken *after* the dump, at a recorded position in the binary log. The restored copy can only match if both the dump and the logs are good. [Design](docs/design.md) explains the reasons.

## Requirements

- Windows 10 or 11, or Windows Server, with Windows PowerShell 5.1 or PowerShell 7
- MySQL Server 8.0 or 8.4 with binary logging on, and MySQL Shell of the same series
- Free disk space for the backups, plus about twice the size of the database during a check

## Quick start

Run these in PowerShell from this folder:

```powershell
powershell -ExecutionPolicy Bypass -File Initialize-Backup.ps1 -AdminConnection C:\path\admin.cnf -BackupRoot E:\MySqlBackup
powershell -ExecutionPolicy Bypass -File Invoke-BackupJob.ps1
powershell -ExecutionPolicy Bypass -File Register-BackupTasks.ps1 -WhatIf
```

`admin.cnf` is a MySQL option file with an administrator login. It is used once, to create the `backup_agent` account. For MySQL 8.4, add `-MySqlBin` and `-ShellBin`.

Without `-WhatIf`, the last command adds a daily backup and a log copy every 15 minutes to Windows Task Scheduler. On a server, run it as administrator with `-WhenLoggedOff`.

Then set `SecondCopy` and `AlertWebhook` in `config.psd1`. [Configuration](docs/configuration.md) describes every setting.

## Commands

| Script | Purpose |
|---|---|
| `Initialize-Backup.ps1` | Create the account, the folder and the settings |
| `Invoke-BackupJob.ps1` | Back up, check, clean up, copy, report |
| `Copy-BinaryLogs.ps1` | Archive new binary logs |
| `Get-BackupHealth.ps1` | Exit code 0, 1 or 2 for monitoring; `-Json` for details |
| `Find-LogEvent.ps1` | Find a statement and the position just before it |
| `Restore-MySql.ps1` | Rebuild the database at a chosen moment on a new server |
| `Stop-RestoredServer.ps1` | Stop such a server |
| `Register-BackupTasks.ps1` | Add the scheduled tasks, or remove them with `-Remove` |

`Get-Help .\Restore-MySql.ps1 -Full` shows the parameters of a script.

## Recover from an accident

```powershell
powershell -ExecutionPolicy Bypass -File Find-LogEvent.ps1 -Pattern 'DROP TABLE'
powershell -ExecutionPolicy Bypass -File Restore-MySql.ps1 -Directory E:\Restore\incident1 -StopAtPosition binlog.000042:1834
```

This starts a new server next to the source and never changes the source. The [runbook](docs/runbook.md) covers the steps after that.

## Performance

Measured before version 1.0 on a Windows laptop with MySQL 8.0.40, on a database of 530 MB with 988,668 billing transactions. One run each.

| Step | Result |
|---|---|
| Backup | 6 s, 53 MB on disk |
| Restore, including log replay | 38 s |
| Recovery of a table dropped after the backup | 39 s, all 2,000 rows |

## Limits

- Backups are protected by Windows permissions but not encrypted. Use BitLocker or an encrypted drive for both copies.
- MySQL Shell makes a logical dump. For databases of hundreds of gigabytes, a physical backup tool restores faster.
- `FLOAT` keeps about six digits in any text dump. The backup warns and names the columns.
- A table with `FLOAT` values and no primary key cannot be rolled forward past a change to its existing rows. The report warns about such tables.
- MyISAM tables cannot be copied consistently while in use. The report warns about them.
- Views on missing tables cannot be restored. They are left out with a warning, and their text is kept.
- Events that MySQL deletes when they expire are backed up but not compared.

## Documents

[Configuration](docs/configuration.md) · [Runbook](docs/runbook.md) · [Design](docs/design.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

## License

[MIT](LICENSE)
