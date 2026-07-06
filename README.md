# CapabilityAccessManager SQLite WAL Maintenance

This folder contains a PowerShell script that:

- Downloads and installs the official SQLite command-line tool for Windows if `sqlite3.exe` is not already present.
- Locates the Windows `ProgramData` folder from the OS at runtime instead of assuming `C:\ProgramData`.
- Targets the `CapabilityAccessManager.db` database in the Windows Capability Access Manager folder.
- Temporarily grants the current elevated administrator access to the database files.
- Runs the following SQLite maintenance commands:

```sql
PRAGMA journal_size_limit = 4194304;
PRAGMA wal_autocheckpoint = 500;
PRAGMA wal_checkpoint(TRUNCATE);
```

- Restores the original ACLs after the database commands finish.

## Files

- [Install-SqliteAndTune-CapabilityAccessManager.ps1](./Install-SqliteAndTune-CapabilityAccessManager.ps1)

## What Problem This Is Trying To Mitigate

This script is aimed at a Windows issue where the `CapabilityAccessManager.db-wal` file can grow far beyond its expected size instead of being checkpointed and reduced normally. Reports in the linked article describe the WAL file consuming large amounts of disk space, sometimes tens or even hundreds of gigabytes, which can lead to low-disk-space incidents and unstable devices.

The article explains the issue as heavy or repeated writes hitting the Capability Access Manager SQLite database fast enough that the write-ahead log keeps growing while normal checkpointing fails to keep up. This script does not delete the database; instead, it applies SQLite WAL and checkpoint settings intended to encourage the log to truncate and stay bounded.

This is a mitigation script, not a confirmed vendor-supported permanent fix.

## Reference

- Source article: [Out of Control Capability Access Manager.db-Wal File Size](https://azuretothemax.net/2026/04/22/out-of-control-capabilityaccessmanager-db-wal-file-size/)

## Requirements

- Windows
- PowerShell running as Administrator
- Network access to download the official SQLite Windows tools from `https://sqlite.org`
- Permission to run PowerShell scripts

## ExecutionPolicy

If script execution is blocked, open an elevated PowerShell window and set a temporary execution policy for the current session:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

That change only affects the current PowerShell session and does not permanently change the machine policy.

If your environment requires a different policy standard, `RemoteSigned` may also be sufficient when allowed by your organization:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
```

## How To Use

1. Open PowerShell as Administrator.
2. If needed, allow script execution for the current session:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

3. Change to this folder:

```powershell
Set-Location (Join-Path $env:ProgramData "Microsoft\Windows\CapabilityAccessManager")
```

4. Run the script:

```powershell
.\Install-SqliteAndTune-CapabilityAccessManager.ps1
```

## What The Script Does Step By Step

1. Confirms the shell is elevated.
2. Resolves the OS `ProgramData` location using the Windows special folder API.
3. Builds the path to the Capability Access Manager database from that resolved location.
4. Downloads the current official SQLite CLI package from the SQLite website if needed.
5. Installs `sqlite3.exe` into `C:\Program Files\SQLite3` and adds it to the machine `PATH` if it is not already installed.
6. Backs up the current ACLs for the database files.
7. Temporarily takes ownership of the database files and grants the current administrator `Modify`.
8. Executes the SQLite PRAGMA commands against `CapabilityAccessManager.db`.
9. Restores the original ACLs.

## Important Notes

- The script intentionally does **not** set the folder owner to `Everyone`. That would reduce security on a protected Windows location.
- The script currently operates on the database files only: `CapabilityAccessManager.db`, `CapabilityAccessManager.db-wal`, and `CapabilityAccessManager.db-shm`.
- Because this touches a protected Windows database, test it carefully before broad deployment.
- I did not document this as a Microsoft-supported remediation because the linked article describes the broader issue and mitigation landscape, not an official supported repair workflow for this exact script.
