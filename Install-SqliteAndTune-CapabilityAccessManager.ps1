#requires -RunAsAdministrator
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

function Write-Step {
    param([string]$Message)
    Write-Host "[+] $Message" -ForegroundColor Cyan
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Install-Sqlite3Cli {
    param(
        [string]$InstallRoot = "$env:ProgramFiles\SQLite3"
    )

    $sqliteExe = Join-Path $InstallRoot "sqlite3.exe"
    if (Test-Path -LiteralPath $sqliteExe) {
        Write-Step "sqlite3.exe is already installed at $sqliteExe"
        return $sqliteExe
    }

    Write-Step "Downloading the latest official SQLite command-line tools for Windows x64"
    $downloadPage = Invoke-WebRequest -Uri "https://sqlite.org/download.html" -UseBasicParsing
    $relativeZip = $null

    # SQLite publishes a machine-readable CSV block in an HTML comment specifically for scripts.
    $scriptDataMatch = [regex]::Match(
        $downloadPage.Content,
        '(?s)<!--\s*Download product data for scripts to read\s*(?<csv>.*?)-->',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($scriptDataMatch.Success) {
        $csvLines = $scriptDataMatch.Groups["csv"].Value -split "`r?`n"
        foreach ($line in $csvLines) {
            $entryMatch = [regex]::Match(
                $line.Trim(),
                '^PRODUCT,[^,]+,(?<path>[^,]*sqlite-tools-win-x64-\d+\.zip),',
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
            if ($entryMatch.Success) {
                $relativeZip = $entryMatch.Groups["path"].Value
                break
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($relativeZip)) {
        $relativeZip = [regex]::Match(
            $downloadPage.Content,
            '(?<path>(?:\d{4}/)?sqlite-tools-win-x64-\d+\.zip)',
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
        ).Groups["path"].Value
    }

    if ([string]::IsNullOrWhiteSpace($relativeZip)) {
        throw "Could not find the SQLite Windows x64 tools ZIP on https://sqlite.org/download.html"
    }

    $zipUri = if ($relativeZip -match '^https?://') {
        $relativeZip
    } else {
        [Uri]::new([Uri]"https://sqlite.org/download.html", $relativeZip).AbsoluteUri
    }

    $tempRoot = Join-Path $env:TEMP ("sqlite3-install-" + [guid]::NewGuid().ToString("N"))
    $zipPath = Join-Path $tempRoot "sqlite-tools-win-x64.zip"

    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $InstallRoot -Force | Out-Null

    try {
        Invoke-WebRequest -Uri $zipUri -OutFile $zipPath -UseBasicParsing
        Expand-Archive -LiteralPath $zipPath -DestinationPath $InstallRoot -Force
    }
    finally {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    if (-not (Test-Path -LiteralPath $sqliteExe)) {
        throw "SQLite CLI download succeeded but sqlite3.exe was not found in $InstallRoot"
    }

    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $pathEntries = @($machinePath -split ";" | Where-Object { $_ })
    if ($pathEntries -notcontains $InstallRoot) {
        Write-Step "Adding $InstallRoot to the machine PATH"
        $newPath = (($pathEntries + $InstallRoot) | Select-Object -Unique) -join ";"
        [Environment]::SetEnvironmentVariable("Path", $newPath, "Machine")
    }

    if (($env:Path -split ";") -notcontains $InstallRoot) {
        $env:Path = "$InstallRoot;$env:Path"
    }

    Write-Step "Installed sqlite3.exe to $sqliteExe"
    return $sqliteExe
}

function Save-AclSnapshot {
    param(
        [string[]]$Paths,
        [string]$OutputFile
    )

    $snapshot = foreach ($path in $Paths) {
        if (Test-Path -LiteralPath $path) {
            [pscustomobject]@{
                Path = $path
                Acl  = Get-Acl -LiteralPath $path
            }
        }
    }

    $snapshot | Export-Clixml -LiteralPath $OutputFile
}

function Restore-AclSnapshot {
    param([string]$InputFile)

    if (-not (Test-Path -LiteralPath $InputFile)) {
        return
    }

    $snapshot = Import-Clixml -LiteralPath $InputFile
    foreach ($entry in $snapshot) {
        if (Test-Path -LiteralPath $entry.Path) {
            Set-Acl -LiteralPath $entry.Path -AclObject $entry.Acl
        }
    }
}

function Grant-TemporaryDbAccess {
    param(
        [string[]]$Paths,
        [string]$Identity
    )

    foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path)) {
            continue
        }

        Write-Step "Taking temporary ownership of $path"
        & takeown.exe /F $path /A | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to take ownership of $path"
        }

        Write-Step "Granting temporary Modify permission to $Identity on $path"
        & icacls.exe $path /grant:r "${Identity}:(M)" /C | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to grant permissions on $path"
        }
    }
}

if (-not (Test-IsAdmin)) {
    throw "Run this script from an elevated PowerShell window."
}

$programDataRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
if ([string]::IsNullOrWhiteSpace($programDataRoot)) {
    throw "Unable to resolve the ProgramData folder from the current OS."
}

$targetDir = Join-Path $programDataRoot "Microsoft\Windows\CapabilityAccessManager"
$dbPath = Join-Path $targetDir "CapabilityAccessManager.db"
$dbWalPath = "$dbPath-wal"
$dbShmPath = "$dbPath-shm"
$targetFiles = @($dbPath, $dbWalPath, $dbShmPath)

if (-not (Test-Path -LiteralPath $dbPath)) {
    throw "Database not found: $dbPath"
}

$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$aclBackup = Join-Path $env:TEMP ("capabilityaccessmanager-acl-" + [guid]::NewGuid().ToString("N") + ".clixml")
$sql = @'
PRAGMA journal_size_limit = 4194304;
PRAGMA wal_autocheckpoint = 500;
PRAGMA wal_checkpoint(TRUNCATE);
'@

Write-Warning "This script does NOT set the folder owner to Everyone."
Write-Warning "Instead, it temporarily grants the current administrator access to the database files only, then restores the original ACLs."

$sqliteExe = Install-Sqlite3Cli

try {
    Write-Step "Saving original ACLs"
    Save-AclSnapshot -Paths $targetFiles -OutputFile $aclBackup

    Grant-TemporaryDbAccess -Paths $targetFiles -Identity $currentUser

    Write-Step "Executing PRAGMA statements against $dbPath"
    $sql | & $sqliteExe $dbPath
    if ($LASTEXITCODE -ne 0) {
        throw "sqlite3.exe returned exit code $LASTEXITCODE"
    }

    Write-Step "Completed successfully"
}
finally {
    Write-Step "Restoring original ACLs"
    Restore-AclSnapshot -InputFile $aclBackup
    Remove-Item -LiteralPath $aclBackup -Force -ErrorAction SilentlyContinue
}
