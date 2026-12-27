# Design

## Decisions

**Checksums are taken after the dump.** MySQL Shell takes its own snapshot, and checksums cannot be computed inside it. A later position can be reached by replaying logs; an earlier one cannot. As a result, every check also proves the logs.

**The lock on the source is short.** `FLUSH TABLES WITH READ LOCK` is held only while the snapshot starts and the position is read. It gives up after 30 seconds, because all writes wait behind it while it waits for a long query.

**A backup is unproven until it has been restored.** Retention counts verified backups only. A failed one never replaces a good one.

**Unfinished work is never mistaken for finished work.** Files are written under a temporary name and renamed at the end. Locks belong to the process, so a crash releases them. The next job removes what a killed one left behind.

**Every backup stays with its own logs.** After `RESET`, the source uses the same log names again. The old series is set aside, and a backup is only ever combined with the series it began in.

**Restores go to a new server.** It listens on this computer only, with events and binary logging off. The source is never changed.

**Saved logins are ignored.** A login stored with `mysql_config_editor` overrides every option file. It could send a command for a temporary server to a live one.

**Two column types are compared as text.** `FLOAT` and `JSON` do not survive a text dump byte for byte, so `CHECKSUM TABLE` cannot match for tables that use them.

## Recovery targets

| Target | Meaning | Here |
|---|---|---|
| RPO | How much work can be lost | At most the interval between log copies, 15 minutes by default |
| RTO | How long recovery takes | The restore time in the report, plus the steps in the [runbook](runbook.md) |

A replica does not replace a backup: it repeats a mistaken `DROP TABLE` within moments.

## Code

| Path | Content |
|---|---|
| `*.ps1` | Entry points. They read parameters and set exit codes, and hold no rules |
| `src/BackupTools/Public` | Functions the scripts use, one per file |
| `src/BackupTools/Private` | Internal functions, grouped by subject |
| `tests/unit` | Rules, tested in seconds without MySQL |
| `tests/integration` | Behaviour, tested against real temporary servers |

The manifest of a backup has a `format` number. A newer tool can read the backups of an older one.
