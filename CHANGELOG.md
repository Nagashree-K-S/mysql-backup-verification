# Changelog

This file follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-27

### Added

- Full backups with MySQL Shell, each restored to a separate server and compared with the source.
- Archiving of binary logs and recovery to a time or an exact position.
- Second copy of verified backups and logs on another disk or a network share.
- Alerts to a webhook, `status.json`, and `Get-BackupHealth.ps1` for monitoring systems.
- Scheduled tasks that can run while nobody is logged on, and `-Remove` to delete them.
- Retention that counts only verified backups.
- Support for encrypted binary logs, partial revokes and page sizes other than 16 KB.

### Security

- Logins saved with `mysql_config_editor` are ignored, because they could redirect commands to another server.
- The settings file is readable only by its owner, administrators and the system.

[1.0.0]: https://github.com/Nagashree-K-S/mysql-backup-verification/releases/tag/v1.0.0
