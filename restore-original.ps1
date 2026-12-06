<#
.SYNOPSIS
    Restores a backup of Paraline's app.asar created by patch-paraline.ps1.

.DESCRIPTION
    The patch script stores a copy of the original app.asar in the backups\
    folder next to this repository. This script lists the available backups,
    lets you pick one, stops Paraline and puts the backup back.

    Only use a backup that was created from the same Paraline version that is
    currently installed. Restoring a backup from another version can break the
    application. The script warns when it detects a version mismatch.

.PARAMETER InstallDir
    Paraline installation folder (the one containing Paraline.exe).

.PARAMETER BackupFile
    Path to a specific app.asar backup. If omitted, backups in backups\ are used.

.PARAMETER Yes
    Skip the confirmation prompt.

.PARAMETER NoRestart
    Do not start Paraline after restoring.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\restore-original.ps1

.EXAMPLE
    .\scripts\restore-original.ps1 -BackupFile .\backups\app.asar.v2.7.0.20261206-183348 -Yes
#>
[CmdletBinding()]
param(
    [string]$InstallDir,
    [string]$BackupFile,
    [switch]$Yes,
    [switch]$NoRestart
)

$ErrorActionPreference = 'Stop'

$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$RepoRoot = Split-Path -Parent $ScriptRoot
$BackupRoot = Join-Path $RepoRoot 'backups'

function Resolve-ParalineInstallDir {
    param([string]$Requested)

    $candidates = New-Object System.Collections.ArrayList
    if ($Requested) { [void]$candidates.Add($Requested) }
    if ($env:LOCALAPPDATA) { [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\Paraline')) }
    if ($env:ProgramFiles) { [void]$candidates.Add((Join-Path $env:ProgramFiles 'Paraline')) }
    foreach ($name in @('ProgramFiles(x86)', 'ProgramW6432')) {
        $base = [Environment]::GetEnvironmentVariable($name)
        if ($base) { [void]$candidates.Add((Join-Path $base 'Paraline')) }
    }

    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'Paraline.exe'))) {
            return (Resolve-Path -LiteralPath $dir).Path
        }
    }

    throw 'Paraline was not found. Use -InstallDir to point to the folder that contains Paraline.exe.'
}

function Get-AsarPackageVersion {
    param([Parameter(Mandatory = $true)][string]$AsarPath)

    $fs = $null
    try {
        $fs = [IO.File]::OpenRead($AsarPath)
        $br = New-Object IO.BinaryReader($fs)
        $null = $br.ReadUInt32()
        $headerPickleSize = $br.ReadUInt32()
        $headerPickle = $br.ReadBytes($headerPickleSize)

        $jsonSize = [BitConverter]::ToUInt32($headerPickle, 4)
        $root = ([Text.Encoding]::UTF8.GetString($headerPickle, 8, $jsonSize) | ConvertFrom-Json)
        $entry = $root.files.'package.json'
        if (-not $entry -or $entry.files) { return $null }

        $baseOffset = [int64](8 + $headerPickleSize)
        $fs.Position = $baseOffset + [int64]$entry.offset
        $buffer = New-Object byte[] ([int]$entry.size)
        $read = 0
        while ($read -lt $buffer.Length) {
            $n = $fs.Read($buffer, $read, $buffer.Length - $read)
            if ($n -le 0) { return $null }
            $read += $n
        }

        return (([Text.Encoding]::UTF8.GetString($buffer)) | ConvertFrom-Json).version
    } catch {
        return $null
    } finally {
        if ($fs) { $fs.Close() }
    }
}

# ---------------------------------------------------------------------------

$install = Resolve-ParalineInstallDir -Requested $InstallDir
$asarPath = Join-Path $install 'resources\app.asar'
$exePath = Join-Path $install 'Paraline.exe'

if (-not (Test-Path -LiteralPath $asarPath)) {
    throw "app.asar not found: $asarPath"
}

if (-not $BackupFile) {
    $backups = @()
    if (Test-Path -LiteralPath $BackupRoot) {
        $backups = @(Get-ChildItem -LiteralPath $BackupRoot -File -Filter 'app.asar*' |
            Sort-Object LastWriteTime -Descending)
    }

    if ($backups.Count -eq 0) {
        throw "No backups found in $BackupRoot. Pass -BackupFile <path> explicitly."
    }

    if ($backups.Count -eq 1) {
        $BackupFile = $backups[0].FullName
    } else {
        Write-Host 'Available backups (newest first):'
        for ($i = 0; $i -lt $backups.Count; $i++) {
            Write-Host ('  [{0}] {1}  ({2:yyyy-MM-dd HH:mm})' -f ($i + 1), $backups[$i].Name, $backups[$i].LastWriteTime)
        }
        $answer = Read-Host 'Choose a backup number (press Enter for the newest)'
        if ([string]::IsNullOrWhiteSpace($answer)) {
            $BackupFile = $backups[0].FullName
        } else {
            $index = 0
            if (-not [int]::TryParse($answer, [ref]$index) -or $index -lt 1 -or $index -gt $backups.Count) {
                throw 'Invalid selection.'
            }
            $BackupFile = $backups[$index - 1].FullName
        }
    }
}

if (-not (Test-Path -LiteralPath $BackupFile)) {
    throw "Backup file not found: $BackupFile"
}
$BackupFile = (Resolve-Path -LiteralPath $BackupFile).Path

$backupVersion = Get-AsarPackageVersion -AsarPath $BackupFile
$currentVersion = Get-AsarPackageVersion -AsarPath $asarPath
if ($backupVersion -and $currentVersion -and $backupVersion -ne $currentVersion) {
    Write-Warning "The backup is from Paraline $backupVersion, but the installed version is $currentVersion. Restoring it may break the app."
}

Write-Host "Backup:  $BackupFile"
Write-Host "Target:  $asarPath"

if (-not $Yes) {
    $answer = Read-Host 'Replace the installed app.asar with this backup? (y/N)'
    if ($answer -notmatch '^[yY]') {
        Write-Host 'Cancelled.'
        exit 0
    }
}

$running = @(Get-Process -Name 'Paraline*' -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    Write-Host 'Stopping Paraline...'
    $running | Stop-Process -Force
    Start-Sleep -Milliseconds 1500
    if (@(Get-Process -Name 'Paraline*' -ErrorAction SilentlyContinue).Count -gt 0) {
        throw 'Paraline is still running. Close it manually and run the script again.'
    }
}

Copy-Item -LiteralPath $BackupFile -Destination $asarPath -Force
$backupSize = (Get-Item -LiteralPath $BackupFile).Length
$installedSize = (Get-Item -LiteralPath $asarPath).Length
if ($backupSize -ne $installedSize) {
    throw "Failed to restore app.asar: size mismatch ($installedSize vs $backupSize)."
}

Write-Host 'Original app.asar restored.' -ForegroundColor Green

if (-not $NoRestart) {
    Start-Process -FilePath $exePath -WorkingDirectory $install
    Start-Sleep -Seconds 3
    Write-Host 'Paraline restarted.'
} else {
    Write-Host 'Paraline was not restarted (-NoRestart).'
}
