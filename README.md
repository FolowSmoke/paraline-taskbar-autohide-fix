[Uploading README.md…]()
# Paraline Taskbar Auto-Hide Fix (unofficial)

An unofficial community patch for [Paraline](https://github.com/SamXop123/Paraline) that restores the Windows auto-hide taskbar behavior while the visualizer is running.

> This project is not affiliated with, endorsed by, or supported by the Paraline author. Use it at your own risk.

## The problem

When **Settings → Personalization → Taskbar → Automatically hide the taskbar** is enabled, the taskbar stops sliding back up when the mouse is moved to the screen edge while Paraline is running. The issue is most noticeable in fullscreen and maximized applications: the taskbar never appears no matter where the cursor is moved.

## Why it happens

Paraline renders its visualizer in a transparent, frame-less, always-on-top window that covers the whole display. While the taskbar is hidden, Windows keeps a small hover strip (about 2 px) at the screen edge, and Explorer watches that strip to decide when to reveal the taskbar.

The Paraline overlay covers the strip, so Explorer never receives the hover event and the taskbar stays hidden.

## What the patch does

The patch changes Paraline's own window-sizing logic inside the installed `resources\app.asar`:

- the overlay window is made a few pixels smaller on the taskbar edge, leaving the hidden hover strip uncovered;
- this is applied only when auto-hide is enabled;
- bottom, top, left and right taskbar positions are supported;
- the overlay stays click-through, so taskbar buttons and tray icons still receive clicks;
- the taskbar state is re-read periodically and on display changes, so toggling auto-hide is picked up without a permanent change.

Nothing else is modified. If auto-hide is disabled, the overlay covers the full screen exactly as before.

## Requirements

- Windows 10 or Windows 11
- Paraline 2.x installed (tested with 2.7.0)
- Windows PowerShell 5.1 (included with Windows)

No Node.js, npm, Python or administrator rights are required for a default per-user installation.

## Usage

1. Close Paraline (the script also stops it automatically).
2. Download or clone this repository.
3. Right-click `scripts\patch-paraline.ps1` and choose **Run with PowerShell**.

   Or run it from a PowerShell window:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\patch-paraline.ps1
   ```

4. The script:
   - finds the Paraline installation;
   - extracts `resources\app.asar` to a temporary folder;
   - replaces the overlay bounds calculation in `main.js`;
   - validates the result with the bundled Electron runtime (`--check`);
   - saves the current `app.asar` to `backups\`;
   - installs the patched file and restarts Paraline.

### Options

| Option | Description |
| --- | --- |
| `-InstallDir "D:\Paraline"` | Use a custom installation folder |
| `-NoRestart` | Do not start Paraline when finished |
| `-KeepWorkDir` | Keep temporary files for debugging |

## Verify

1. Make sure Paraline is running.
2. Open any application fullscreen or maximized.
3. Move the mouse to the bottom edge of the screen (or whichever edge the taskbar uses).
4. The taskbar should slide up.
5. Click a taskbar button — it should work normally.

## After a Paraline update

An update replaces `app.asar`, so the fix disappears. Run `scripts\patch-paraline.ps1` again after updating. The script creates a new backup and leaves previous backups untouched.

## Restore / uninstall

Run `scripts\restore-original.ps1`. It lists the backups in `backups\` and asks which one to restore, then restarts Paraline.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\restore-original.ps1
```

You can also point it at a specific file:

```powershell
.\scripts\restore-original.ps1 -BackupFile .\backups\app.asar.v2.7.0.20261206-183348 -Yes
```

> Restore a backup only on the Paraline version it was taken from. The script warns when the versions differ.

## Troubleshooting

**"Paraline was not found"**
Pass the installation folder explicitly: `-InstallDir "C:\Path\To\Paraline"`.

**"Unsupported Paraline version"**
The application code changed and the patch anchors no longer exist. Nothing is modified in this case. Open an issue with your Paraline version.

**SmartScreen or antivirus warning**
The scripts modify files inside an installed application, which some scanners flag. The full source is in this repository; review it before running. You can also run the script from a PowerShell window with `-ExecutionPolicy Bypass`.

**The taskbar still does not appear**
Check that auto-hide is enabled for the taskbar on the display you are testing, and that no other always-on-top overlay (for example a separate visualizer or widget) covers the same edge. Include your Windows and Paraline versions in an issue.

## Technical details

The patch inserts a small helper into `main.js`:

1. It reads `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3` and inspects the binary `Settings` value: bit 0 of byte 8 is the auto-hide flag, byte 12 is the taskbar edge (0 = left, 1 = top, 2 = right, 3 = bottom).
2. When auto-hide is on, the overlay bounds are reduced by 2 DIP on that edge before `BrowserWindow.setBounds()` / window creation.
3. The result is cached for 30 seconds to avoid querying the registry on every resize.

The rest of Paraline is unchanged, and no Paraline code or assets are redistributed by this repository.

## Disclaimer

This is an unofficial patch that modifies files inside an installed third-party application. Back up your data and use it at your own risk. The authors provide no warranty and are not responsible for breakage, data loss, or issues caused by application updates.

Paraline is a separate project by [SamXop123](https://github.com/SamXop123/Paraline). Please report patch-specific issues here and Paraline-specific issues upstream.

## License

The scripts and documentation in this repository are released under the MIT License. See [LICENSE](LICENSE).

---

Русская версия: [README.ru.md](README.ru.md)
