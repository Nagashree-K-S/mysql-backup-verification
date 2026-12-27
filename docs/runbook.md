# Runbook

## The report says "Needs attention"

Open `report.html` in the backup folder. Details are in `log`.

| Message | What to do |
|---|---|
| There is no verified backup | Run `Invoke-BackupJob.ps1` and read the error |
| The newest verified backup is older than ... | Check in Task Scheduler that the job runs |
| Binary logs were last copied at ... | Run `Copy-BinaryLogs.ps1`; check the source and the task |
| File ... is damaged or missing | Take a new backup now, then check the disk |
| Table ... has different contents | Do not rely on this backup. Take a new one; if it repeats, investigate the table |
| The source deleted binary logs before they were copied | Take a new backup now, then raise `binlog_expire_logs_seconds` or copy more often |
| The source has restarted its binary logs | Take a new backup now. Older ones cannot be rolled forward |
| Another backup job is already running | Wait. If nothing is running, no action is needed: the lock ends with its process |

## Someone dropped a table or deleted rows

1. **Stop the application** from writing to that table, if possible.
2. Find the statement. Add `-IncludeRows` and `-Since` for a `DELETE` or `UPDATE`.
   `Find-LogEvent.ps1 -Pattern 'DROP TABLE'`
3. Restore to the position shown, in a new folder on a disk with enough space.
   `Restore-MySql.ps1 -Directory E:\Restore\incident1 -StopAtPosition binlog.000042:1834`
4. Check the data on the restored server, using the connection file the script prints.
5. Copy the table back through a separate database. The dump file starts with `DROP TABLE IF EXISTS`, so **never load it straight into the live database**.

   ```powershell
   $bin = 'C:\Program Files\MySQL\MySQL Server 8.0\bin'
   & "$bin\mysqldump.exe" --defaults-extra-file=E:\Restore\incident1\client.cnf --set-gtid-purged=OFF --result-file=E:\Restore\orders.sql shop orders
   & "$bin\mysql.exe" --defaults-extra-file=C:\path\admin.cnf -e "CREATE DATABASE recovered"
   & "$bin\mysql.exe" --defaults-extra-file=C:\path\admin.cnf recovered -e "source E:/Restore/orders.sql"
   ```

   Compare `recovered.orders` with what you expect. Then, for a dropped table, run `RENAME TABLE recovered.orders TO shop.orders`. For deleted rows, insert only the missing ones. If the table has triggers, drop them in `recovered` first and create them again afterwards, because MySQL cannot rename such a table into another database.

6. Stop the restored server: `Stop-RestoredServer.ps1 -Directory E:\Restore\incident1`
7. Take a new backup, and write down what happened.

`-StopAt` takes a UTC time and works in whole seconds. If a good change and the accident share a second, use `-StopAtPosition`.

## The database server is lost

1. Install the same MySQL version on a new machine and copy the backup folder there.
2. Run `Restore-MySql.ps1 -Directory ... -Latest`. It ends at the last copied binary log, so up to one copy interval of work is lost.
3. The restored server is for getting data out: binary logging and events are off, and it listens on that computer only. Dump it, load it into the permanent server, and turn events on there.

## Every three months

Recover a table by hand, following this page, and note how long it took. The nightly check proves the files; this proves the people and the instructions.
