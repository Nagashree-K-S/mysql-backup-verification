# Contributing

## Tests

The linter and the unit tests take seconds and do not need MySQL:

```powershell
Install-Module PSScriptAnalyzer -RequiredVersion 1.24.0 -Scope CurrentUser
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -SkipPublisherCheck
./tests/Invoke-Checks.ps1
```

The integration tests start their own temporary servers and never use an existing one. They need MySQL 8.0 in its usual folder, or a downloaded copy:

```powershell
$mysql = ./tests/integration/Install-MySql.ps1 -Version 8.4 -Directory .mysql
./tests/integration/Invoke-Tests.ps1 @mysql
```

They take several minutes. If memory is short, add `-Parallel 2`. CI runs everything on MySQL 8.0 and 8.4.

## Rules

- The code must work in Windows PowerShell 5.1 and PowerShell 7.
- Every fix comes with a test that fails without it.
- Rules belong in the module. The scripts in the main folder only read parameters and set exit codes.
- Never put a password on a command line or in a log.
- A change to `manifest.json` must keep older backups readable.
- Describe changes for users in `CHANGELOG.md`.

## Release

1. Set `ModuleVersion` in `src/BackupTools/BackupTools.psd1` and add the version to `CHANGELOG.md`.
2. Merge to `main` and wait for CI.
3. Push a tag such as `v1.0.0`. The release is built from it.
