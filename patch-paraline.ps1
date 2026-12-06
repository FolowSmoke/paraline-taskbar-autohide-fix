<#
.SYNOPSIS
    Unofficial patch for Paraline that restores the Windows auto-hide taskbar reveal.

.DESCRIPTION
    Paraline renders its visualizer in a transparent, always-on-top, full-screen
    window. While the taskbar is set to auto-hide, Windows keeps a small hover
    strip (~2 px) at the screen edge. The overlay covers that strip, so Explorer
    never sees the mouse and the taskbar never slides back up.

    This script patches the installed resources\app.asar so the overlay window is
    a few pixels smaller on the taskbar edge. The strip stays uncovered, the
    taskbar reveals again, and the overlay remains click-through.

    The change is applied only while auto-hide is enabled. Bottom, top, left and
    right taskbars are supported. When auto-hide is disabled, nothing changes.

.PARAMETER InstallDir
    Paraline installation folder (the one containing Paraline.exe).
    Auto-detected in %LOCALAPPDATA%\Programs\Paraline and Program Files.

.PARAMETER NoRestart
    Do not start Paraline after patching.

.PARAMETER KeepWorkDir
    Keep the temporary extraction folder (useful for debugging).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\patch-paraline.ps1

.EXAMPLE
    .\scripts\patch-paraline.ps1 -InstallDir "D:\Paraline" -NoRestart
#>
[CmdletBinding()]
param(
    [string]$InstallDir,
    [switch]$NoRestart,
    [switch]$KeepWorkDir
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

function Expand-Asar {
    param(
        [Parameter(Mandatory = $true)][string]$AsarPath,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $fs = [IO.File]::OpenRead($AsarPath)
    try {
        $br = New-Object IO.BinaryReader($fs)
        $null = $br.ReadUInt32()
        $headerPickleSize = $br.ReadUInt32()
        $headerPickle = $br.ReadBytes($headerPickleSize)
        if ($headerPickle.Length -ne $headerPickleSize) { throw 'Invalid asar header.' }

        $jsonSize = [BitConverter]::ToUInt32($headerPickle, 4)
        $json = [Text.Encoding]::UTF8.GetString($headerPickle, 8, $jsonSize)
        $baseOffset = [int64](8 + $headerPickleSize)
        $root = $json | ConvertFrom-Json

        New-Item -ItemType Directory -Force -Path $Destination | Out-Null

        function Extract-Node($node, [string]$rel) {
            foreach ($p in $node.files.PSObject.Properties) {
                $entry = $p.Value
                $relPath = if ($rel) { Join-Path $rel $p.Name } else { $p.Name }
                $full = Join-Path $Destination $relPath

                if ($entry.files) {
                    New-Item -ItemType Directory -Force -Path $full | Out-Null
                    Extract-Node $entry $relPath
                } elseif ($entry.unpacked -or $entry.link) {
                    # Unpacked and symlinked entries live outside app.asar and are left untouched.
                } else {
                    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full) | Out-Null
                    $fs.Position = $baseOffset + [int64]$entry.offset
                    $buffer = New-Object byte[] ([int]$entry.size)
                    $read = 0
                    while ($read -lt $buffer.Length) {
                        $n = $fs.Read($buffer, $read, $buffer.Length - $read)
                        if ($n -le 0) { throw "Unexpected end of asar while reading $relPath" }
                        $read += $n
                    }
                    [IO.File]::WriteAllBytes($full, $buffer)
                }
            }
        }

        Extract-Node $root ''
    } finally {
        $fs.Close()
    }
}

function New-Asar {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$OriginalAsar,
        [Parameter(Mandatory = $true)][string]$OutAsar
    )

    $fs = [IO.File]::OpenRead($OriginalAsar)
    try {
        $br = New-Object IO.BinaryReader($fs)
        $null = $br.ReadUInt32()
        $headerPickleSize = $br.ReadUInt32()
        $headerPickle = $br.ReadBytes($headerPickleSize)
    } finally {
        $fs.Close()
    }

    $jsonSize = [BitConverter]::ToUInt32($headerPickle, 4)
    $json = [Text.Encoding]::UTF8.GetString($headerPickle, 8, $jsonSize)
    $root = $json | ConvertFrom-Json

    $entries = New-Object System.Collections.ArrayList

    function Add-Node($node, [string]$rel) {
        foreach ($p in $node.files.PSObject.Properties) {
            $entry = $p.Value
            $relPath = if ($rel) { Join-Path $rel $p.Name } else { $p.Name }

            if ($entry.files) {
                Add-Node $entry $relPath
            } elseif ($entry.unpacked -or $entry.link) {
                # Keep unpacked/link entries exactly as they are.
            } else {
                $source = Join-Path $SourceDir $relPath
                if (-not (Test-Path -LiteralPath $source)) {
                    throw "Missing extracted file: $relPath"
                }
                $bytes = [IO.File]::ReadAllBytes($source)
                [void]$entries.Add([pscustomobject]@{ Entry = $entry; Bytes = $bytes })
            }
        }
    }

    Add-Node $root ''

    $sha = [Security.Cryptography.SHA256]::Create()
    $blockSize = 4194304
    $offset = [int64]0

    foreach ($item in $entries) {
        $entry = $item.Entry
        $bytes = $item.Bytes
        $entry.size = $bytes.Length
        $entry.offset = [string]$offset

        if ($entry.PSObject.Properties.Name -contains 'integrity') {
            $fullHash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
            $blocks = New-Object System.Collections.ArrayList

            if ($bytes.Length -eq 0) {
                $emptyHash = -join ($sha.ComputeHash([byte[]]@()) | ForEach-Object { $_.ToString('x2') })
                [void]$blocks.Add($emptyHash)
            } else {
                for ($i = 0; $i -lt $bytes.Length; $i += $blockSize) {
                    $length = [Math]::Min($blockSize, $bytes.Length - $i)
                    $blockHash = $sha.ComputeHash($bytes, $i, $length)
                    [void]$blocks.Add((-join ($blockHash | ForEach-Object { $_.ToString('x2') })))
                }
            }

            $entry.integrity.algorithm = 'SHA256'
            $entry.integrity.hash = $fullHash
            $entry.integrity.blockSize = $blockSize
            $entry.integrity.blocks = @($blocks)
        }

        $offset += $bytes.Length
    }

    $jsonOut = $root | ConvertTo-Json -Depth 100 -Compress
    $jsonBytes = [Text.Encoding]::UTF8.GetBytes($jsonOut)
    $padding = (4 - ($jsonBytes.Length % 4)) % 4
    $paddedJson = New-Object byte[] ($jsonBytes.Length + $padding)
    [Array]::Copy($jsonBytes, $paddedJson, $jsonBytes.Length)
    for ($i = 0; $i -lt $padding; $i++) {
        $paddedJson[$jsonBytes.Length + $i] = 0x20
    }
    $paddedJsonSize = $paddedJson.Length

    $out = [IO.File]::Create($OutAsar)
    try {
        $writer = New-Object IO.BinaryWriter($out)
        $writer.Write([uint32]4)
        $writer.Write([uint32]($paddedJsonSize + 8))
        $writer.Write([uint32]($paddedJsonSize + 4))
        $writer.Write([uint32]$paddedJsonSize)
        $writer.Write($paddedJson)
        foreach ($item in $entries) {
            $writer.Write($item.Bytes)
        }
        $writer.Flush()
    } finally {
        $out.Close()
    }
}

function Update-OverlaySource {
    param([Parameter(Mandatory = $true)][string]$Path)

    $main = Get-Content -LiteralPath $Path -Raw

    if ($main.Contains('getWindowsTaskbarAutoHideEdge')) {
        return 'already-patched'
    }

    $helper = @'
// Windows keeps a small auto-hide strip of the taskbar at the screen edge. A
// full-screen always-on-top overlay covers that strip and stops Explorer from
// detecting the mouse hover, so the taskbar never slides back up. Leaving the
// strip uncovered keeps the overlay click-through while restoring the taskbar.
let taskbarStateCache = { checkedAt: 0, edge: null };

function getWindowsTaskbarAutoHideEdge() {
  if (process.platform !== "win32") {
    return null;
  }

  const now = Date.now();
  if (now - taskbarStateCache.checkedAt < 30000) {
    return taskbarStateCache.edge;
  }

  let edge = null;

  try {
    const { execFileSync } = require("child_process");
    const output = execFileSync(
      "reg.exe",
      [
        "query",
        "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StuckRects3",
        "/v",
        "Settings"
      ],
      { encoding: "utf8", windowsHide: true }
    );
    const match = output.match(/Settings\s+REG_BINARY\s+([0-9a-f]+)/i);

    if (match) {
      const settings = Buffer.from(match[1], "hex");
      const autoHide = settings.length > 12 && (settings[8] & 0x01) !== 0;
      const edgeMap = { 0: "left", 1: "top", 2: "right", 3: "bottom" };

      if (autoHide) {
        edge = edgeMap[settings[12]] || "bottom";
      }
    }
  } catch (_error) {
    edge = null;
  }

  taskbarStateCache = { checkedAt: now, edge };
  return edge;
}

function getOverlayWindowBounds(display) {
  const bounds = { ...display.bounds };
  const autoHideEdge = getWindowsTaskbarAutoHideEdge();

  if (!autoHideEdge) {
    return bounds;
  }

  // Explorer shows a 2px strip while the taskbar is hidden. Convert that to
  // DIP (Electron window bounds use DIP) and add a little safety margin.
  const scaleFactor = display.scaleFactor || 1;
  const gap = Math.max(2, Math.ceil(2 / scaleFactor));

  if (autoHideEdge === "top") {
    bounds.y += gap;
    bounds.height -= gap;
  } else if (autoHideEdge === "left") {
    bounds.x += gap;
    bounds.width -= gap;
  } else if (autoHideEdge === "right") {
    bounds.width -= gap;
  } else {
    bounds.height -= gap;
  }

  return bounds;
}
'@

    $anchor = 'function applyOverlayWindowDisplayState(overlayWindow, display) {'
    if (-not $main.Contains($anchor)) {
        throw 'Unsupported Paraline version: applyOverlayWindowDisplayState was not found. The patch needs an update.'
    }

    $main = $main.Replace($anchor, $helper + "`r`n`r`n" + $anchor)

    $oldBoundsLine = 'const { bounds } = display;'
    $newBoundsLine = 'const bounds = getOverlayWindowBounds(display);'
    $matches = ([regex]::Matches($main, [regex]::Escape($oldBoundsLine))).Count
    if ($matches -lt 1) {
        throw 'Unsupported Paraline version: overlay bounds assignment was not found. The patch needs an update.'
    }

    $main = $main.Replace($oldBoundsLine, $newBoundsLine)
    [IO.File]::WriteAllText($Path, $main, (New-Object System.Text.UTF8Encoding($false)))

    return $matches
}

# ---------------------------------------------------------------------------

$install = Resolve-ParalineInstallDir -Requested $InstallDir
$resources = Join-Path $install 'resources'
$asarPath = Join-Path $resources 'app.asar'
$exePath = Join-Path $install 'Paraline.exe'

if (-not (Test-Path -LiteralPath $asarPath)) {
    throw "app.asar not found: $asarPath"
}

$workRoot = Join-Path ([IO.Path]::GetTempPath()) ('paraline-taskbar-fix-' + [Guid]::NewGuid().ToString('N'))
$appDir = Join-Path $workRoot 'app'
New-Item -ItemType Directory -Force -Path $workRoot | Out-Null

try {
    Write-Host "Paraline installation: $install"
    Write-Host 'Extracting app.asar...'
    Expand-Asar -AsarPath $asarPath -Destination $appDir

    $mainPath = Join-Path $appDir 'main.js'
    if (-not (Test-Path -LiteralPath $mainPath)) {
        throw "main.js not found inside app.asar ($mainPath)."
    }

    $packagePath = Join-Path $appDir 'package.json'
    $version = 'unknown'
    if (Test-Path -LiteralPath $packagePath) {
        try {
            $version = (Get-Content -LiteralPath $packagePath -Raw | ConvertFrom-Json).version
        } catch {
            $version = 'unknown'
        }
    }
    $safeVersion = if ($version) { $version -replace '[^0-9A-Za-z._-]', '_' } else { 'unknown' }

    $patchResult = Update-OverlaySource -Path $mainPath
    if ($patchResult -eq 'already-patched') {
        Write-Host "app.asar (v$version) is already patched. Nothing to do."
        return
    }
    Write-Host "Patched main.js ($patchResult bounds site(s))."

    Write-Host 'Checking JavaScript syntax with the bundled Electron runtime...'
    $env:ELECTRON_RUN_AS_NODE = '1'
    $checkOut = Join-Path $workRoot 'syntax-check.out'
    $checkErr = Join-Path $workRoot 'syntax-check.err'
    try {
        $checkArgs = '--check "' + $mainPath + '"'
        $checkProc = Start-Process -FilePath $exePath -ArgumentList $checkArgs -NoNewWindow -Wait -PassThru `
            -RedirectStandardOutput $checkOut -RedirectStandardError $checkErr
        $checkExit = $checkProc.ExitCode
    } finally {
        Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
    }

    if ($checkExit -ne 0) {
        Get-Content -LiteralPath $checkOut -ErrorAction SilentlyContinue
        Get-Content -LiteralPath $checkErr -ErrorAction SilentlyContinue
        throw "JavaScript syntax check failed (exit $checkExit). The installed app.asar was not changed."
    }

    Write-Host 'Packing patched app.asar...'
    $patchedAsar = Join-Path $workRoot 'app-patched.asar'
    New-Asar -SourceDir $appDir -OriginalAsar $asarPath -OutAsar $patchedAsar

    if (-not (Test-Path -LiteralPath $BackupRoot)) {
        New-Item -ItemType Directory -Force -Path $BackupRoot | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupPath = Join-Path $BackupRoot ("app.asar.v$safeVersion.$stamp")
    Copy-Item -LiteralPath $asarPath -Destination $backupPath -Force
    Write-Host "Backup: $backupPath"

    $running = @(Get-Process -Name 'Paraline*' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        Write-Host 'Stopping Paraline...'
        $running | Stop-Process -Force
        Start-Sleep -Milliseconds 1500
        if (@(Get-Process -Name 'Paraline*' -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'Paraline is still running. Close it manually and run the script again.'
        }
    }

    Write-Host 'Installing patched app.asar...'
    Copy-Item -LiteralPath $patchedAsar -Destination $asarPath -Force

    $installedSize = (Get-Item -LiteralPath $asarPath).Length
    $patchedSize = (Get-Item -LiteralPath $patchedAsar).Length
    if ($installedSize -ne $patchedSize) {
        throw "Failed to replace app.asar: size mismatch ($installedSize vs $patchedSize)."
    }

    Write-Host 'Done.' -ForegroundColor Green
    Write-Host 'Move the mouse to the hidden taskbar edge to verify that it reveals.'

    if (-not $NoRestart) {
        Start-Process -FilePath $exePath -WorkingDirectory $install
        Start-Sleep -Seconds 3
        Write-Host 'Paraline restarted.'
    } else {
        Write-Host 'Paraline was not restarted (-NoRestart).'
    }
} finally {
    if (-not $KeepWorkDir -and (Test-Path -LiteralPath $workRoot)) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
