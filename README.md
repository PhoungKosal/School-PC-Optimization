# School PC Optimization Kit (Windows 11, 20–30 lab PCs)

You run one file on each PC. It takes about 2 minutes per PC. It changes only safe settings,
saves a backup first, and you can undo everything with one click.

## What is in the folder

| File | What it does |
|---|---|
| `1-OPTIMIZE.bat` | Double-click to optimize this PC |
| `2-UNDO.bat` | Double-click to put every setting back |
| `scripts\` | The PowerShell scripts. Settings are at the top of `Optimize.ps1` |
| `logs\` | Created automatically: one log per PC, plus `inventory.csv` with all PCs |

## What it changes

- Windows Update: no restarts during school hours (default 07:00–17:00). Big yearly upgrades are delayed 180 days. **Security updates still install.**
- Updates are shared between lab PCs over the LAN, so you use less internet.
- Power plan set to High Performance.
- Visual effects set to "best performance" (no animations or transparency). Text stays smooth.
- Game Bar, Widgets, Edge background mode and Store apps running in the background are turned off.
- 2 services only: telemetry (DiagTrack) is disabled, and Maps (MapsBroker) is set to Manual.
- Temp files older than 7 days are deleted.
- It makes sure the weekly defrag is on, which matters for HDDs.
- It **lists** startup programs in the log. It does not turn any of them off.

It does **not** touch Windows Update itself, Defender, Firewall, network, audio, USB,
printing, Windows Search or SysMain. On HDD PCs, SysMain and Search help more than they hurt.

## Before you start (one time, 5 minutes)

1. Open `scripts\Optimize.ps1` in Notepad and check the **SETTINGS** block at the top:
   - `SchoolStartHour` / `SchoolEndHour`: your lesson times
   - `DisableOneDrive`: set it to `$true` only if your school does not use OneDrive
2. Copy the whole folder to a USB stick.

## Rollout: do it in steps

**Step 1: test on 2 PCs.** Use your weakest PC and one good PC.
Double-click `1-OPTIMIZE.bat`, click **Yes**, wait, then restart.
Use each PC for a day and check: login, browser, Office, sound, USB stick, printer,
LAN/internet and your class software.

**Step 2: if both are OK, do 5 PCs.** Then read the logs in `logs\` on the USB stick for any red `FAILED` lines.

**Step 3: do the rest of the PCs.**

**If something breaks:** double-click `2-UNDO.bat` on that PC and restart.

After all PCs are done, open `logs\inventory.csv` in Excel. It shows RAM, disk type and free space for every PC.
Use it to decide which PCs to upgrade first.

> Tip: if you share the folder from your own PC (for example `\\TEACHER-PC\SchoolPC`), you can run
> the .bat straight from the network. Open it with the `\\...` path, not a mapped drive letter like `Z:`,
> because the administrator window cannot see mapped drives. Logs from every PC then go into that one folder.

## Important tips (these help more than any script)

1. **SSD instead of HDD: the biggest win.** A cheap 240 GB SATA SSD makes an old PC feel new.
   Start with the PCs that `inventory.csv` shows as slowest.
2. **RAM: aim for 8 GB.** Upgrade PCs with 4 GB or less first.
3. **Shut down properly at the end of the day** (Start > Power > *Update and shut down*).
   If you just switch the power off, updates keep waiting and then install during lessons.
4. Once a month, choose an "update day": leave the PCs on after school and check
   *Settings > Windows Update* on a few of them.
5. Students should use a **standard account**, not an administrator account. This keeps the PCs clean longer.

## Windows 11 Home?

The script still works on Home, but Windows ignores the Update and Widgets settings there.
The log shows a warning on those PCs.
