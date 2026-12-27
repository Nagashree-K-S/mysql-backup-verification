# Security

## Report a problem

Please do not open a public issue. Use **Report a vulnerability** on the [Security tab](https://github.com/Nagashree-K-S/mysql-backup-verification/security) of this repository. Only the newest version receives fixes.

## What to protect

- **Backups contain everything:** all data, and the password hashes of all accounts. `BackupRoot` is restricted to you, administrators and the system. An existing `SecondCopy` folder keeps its own permissions, so check them.
- **Backups are not encrypted.** Use BitLocker or an encrypted drive.
- `source.cnf` in the backup folder holds the password of `backup_agent`. This account can read all data, but cannot change any.
- `config.psd1` can hold the alert address. Anyone who knows it can post messages.
- Delete `admin.cnf` after the setup. It is not needed again.
- Alerts and reports contain table names and MySQL error messages. Send them only where these may be read.

## How passwords are handled

They are generated at random, passed to MySQL programs in option files, and never put on a command line or in a log. A test searches all output for them.
