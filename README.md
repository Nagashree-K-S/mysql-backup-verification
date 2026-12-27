# MySQL backup verification

A backup is only useful if it can be restored. This tool backs up MySQL, **restores every backup to a separate server, and compares it with the source**. It can also rebuild the database as it was just before an accident.

This is a personal project, tested with generated data.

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

The checksums are taken *after* the dump, at a recorded position in the binary log. The restored copy can only match if both the dump and the logs are good. Row counts, contents, column definitions, indexes, foreign keys, views, procedures, triggers, events, accounts and their permissions are compared, and you can add checks of your own.

## Set it up

You need Windows, MySQL Server 8.0 or 8.4 with binary logging on, and MySQL Shell. Run these in PowerShell from this folder:

```powershell
powershell -ExecutionPolicy Bypass -File Initialize-Backup.ps1 -AdminConnection C:\path\admin.cnf -BackupRoot E:\MySqlBackup
powershell -ExecutionPolicy Bypass -File Invoke-BackupJob.ps1
powershell -ExecutionPolicy Bypass -File Register-BackupTasks.ps1 -WhatIf
```

`admin.cnf` is a MySQL option file with an administrator login. It is used once, to create a `backup_agent` account that can read but not change data. For MySQL 8.4, add `-MySqlBin` and `-ShellBin`. Without `-WhatIf`, the last command adds a daily backup and a log copy every 15 minutes to Windows Task Scheduler.

## Recover from an accident

```powershell
powershell -ExecutionPolicy Bypass -File Find-LogEvent.ps1 -Pattern 'DROP TABLE'
powershell -ExecutionPolicy Bypass -File Restore-MySql.ps1 -Directory E:\Restore\incident1 -StopAtPosition binlog.000042:1834
```

This starts a new server next to the source and never changes the source. The [runbook](docs/runbook.md) covers the steps after that.

## Results

Measured on a Windows laptop with MySQL 8.0.40, on a database of 530 MB with 988,668 billing transactions. One run each.

| Step | Result |
|---|---|
| Backup | 6 s, 53 MB on disk |
| Restore, including log replay | 38 s |
| Recovery of a table dropped after the backup | 39 s, all 2,000 rows |

## What testing with real data found

- **`FLOAT` loses digits.** `mysqldump` and MySQL Shell both write `1.2345678` as `1.23457`. The backup now warns and names the columns.
- **Stale permissions stop a dump.** A grant on a procedure in a dropped database makes MySQL Shell refuse to run. Such grants are now left out and reported.
- **A quiet server could not be verified.** The shortcut that skips empty logs also skipped one the backup needed.
- **A standard `root` account could not be restored,** because of a `PROXY` permission that the first test data did not include.
- **An old backup could be combined with the wrong logs.** When the source restarts its binary logs, the file names begin again. A restore then replayed unrelated logs and reported success. Each backup now stays with its own series of logs.
- **A saved login could redirect commands.** A login stored with `mysql_config_editor` overrides every option file, so a command for the temporary server could reach a live one. Saved logins are now ignored.
- **One broken view spoiled the whole backup.** MySQL refuses to create a view on a dropped table again, so nothing could be loaded. Such views are now left out, reported, and their text is kept.

## Tests

All checks pass: 115 on MySQL 8.0.40 and 114 on 8.4.11, where encrypted logs are not tested. They take about five to seven minutes, two groups at a time:

```powershell
powershell -ExecutionPolicy Bypass -File tests/Invoke-Tests.ps1
```

They cover one changed bit, missing files and logs, too little disk space, a wrong password, two jobs at once, killed jobs, logs deleted, restarted or encrypted on the source, a source that is down, lost permissions, broken views, writes during the backup, GTIDs, binary data and Kannada text. They use temporary servers only. If memory is short, add `-Parallel 2`.

## Limits

- **Keep a second copy elsewhere.** The tool writes to one folder. If that disk or computer is lost, so are the backups. Copy the folder to another machine or to cloud storage.
- Backups are protected by Windows permissions but not encrypted. Use BitLocker or an encrypted drive.
- MySQL Shell makes a logical dump. For databases of hundreds of gigabytes, a physical backup tool restores faster.
- A table with `FLOAT` values and no primary key cannot be rolled forward past a change to its existing rows. The report warns about such tables.
- Events that MySQL deletes when they expire are backed up but not compared.
- MyISAM tables cannot be copied consistently while in use; the report warns about them.
- The scheduled tasks were checked with `-WhatIf` only, not left running for days.

## License

[MIT](LICENSE)
