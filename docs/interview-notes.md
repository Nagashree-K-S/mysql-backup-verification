# Interview notes

**How do you know a backup works?**
I restore it. After each dump I record checksums of every table at a known binary log position. The job restores the dump to a temporary server, replays the logs to that position and compares. That proves the dump and the logs.

**Why take the checksums after the dump?**
MySQL Shell takes its own snapshot, and I cannot run my checksums inside it. A later position is something I can reach by replaying logs. An earlier one is not.

**What are RPO and RTO here?**
RPO is how much work can be lost: at most the log copy interval, 15 minutes by default. RTO is how long recovery takes: 38 seconds for my 530 MB test database, and longer as data grows.

**Why not use a replica as the backup?**
A replica copies a mistaken `DROP TABLE` within moments. A backup lets you go back to before it.

**How do you stop just before a mistake?**
I find the statement with `mysqlbinlog` and stop at the start of its transaction. A time is less exact, because it works in whole seconds.

**How does the snapshot affect the live system?**
`FLUSH TABLES WITH READ LOCK` is held only while the snapshot starts and the position is read. It gives up after 30 seconds, because while it waits for a long query, all writes wait behind it.

**What happens if a backup fails verification?**
It is reported and never counted by the retention rule. Old backups are deleted only when enough newer ones have passed.

**What was the most surprising problem?**
`FLOAT` columns. Every text dump keeps about six digits, so restored values differ slightly. The checksum comparison found it.

**What would you change for a large database?**
Physical backups with Percona XtraBackup or MySQL Enterprise Backup, continuous log streaming, a second copy in cloud storage, and verification on a separate machine.
