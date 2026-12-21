# School PC Optimization Kit (Windows 11 Home/Pro, 20–30 lab PCs)

You run one file on each PC. It takes about 2–3 minutes per PC. It changes only safe settings,
saves a backup before each change, and you can undo everything with one click.
**Security stays on:** the kit never turns off Defender, the Firewall or Windows Update.

## Files

| File | What it does |
|---|---|
| `1-OPTIMIZE.bat` | Double-click to optimize this PC |
| `2-UNDO.bat` | Double-click to put every setting back |
| `scripts\Optimize.ps1` | The settings are at the top (SETTINGS block) |
| `scripts\Restore.ps1`, `scripts\Common.ps1` | Undo script and shared code |
| `pc-names.csv` | Optional list of new PC names by serial number (see *PC names*) |
| `tests\Test-Kit.ps1` | Self-test. Needs no admin rights and changes nothing |
| `logs\` | Created automatically on the USB stick (see below) |

## What it changes

| Area | Change | Home | Pro |
|---|---|:-:|:-:|
| Time | Time zone **UTC+7 Cambodia** (`SE Asia Standard Time`); "set time zone automatically" off; "set time automatically" on; clock synced | ✔ | ✔ |
| Windows Update | No restarts during school hours (default 07:00–17:00). Security updates still install | ✔ | ✔ |
| Windows Update | Big yearly upgrade delayed 180 days | ✘ (Home ignores it, so it is skipped) | ✔ |
| Windows version | Windows Update moves the PC to **25H2** and keeps it there (`TargetWindowsVersion`). A PC that is already newer is not touched | ✘ (Home ignores it) | ✔ |
| Delivery Optimization | LAN mode: lab PCs share update downloads with each other | ✔ | ✔ |
| Power | High Performance plan | ✔ | ✔ |
| Background | Game Bar off, Edge does not run after it is closed, Widgets off, Store apps don't run in the background, OneDrive off (setting) | ✔* | ✔ |
| Cleanup | Storage Sense cleans temp files and Recycle Bin items older than 30 days, every week. **Never touches Downloads** | ✔* | ✔ |
| Services | Only 2: telemetry (DiagTrack) disabled, Maps (MapsBroker) set to Manual | ✔ | ✔ |
| Look | Best-performance visual effects for all users + new accounts. Windows no longer installs "suggested" apps for new accounts | ✔ | ✔ |
| Websites | Edge + Chrome + Firefox: YouTube, TikTok, Roblox, game sites, proxies/VPNs blocked; **18+ sites blocked**; no private windows; SafeSearch forced (Edge/Chrome); no new extensions. See below | ✔ | ✔ |
| Disk | Makes sure weekly defrag is on (important for HDDs) | ✔ | ✔ |
| Temp files | Deletes temp files older than 7 days | ✔ | ✔ |
| PC name | Renames the PC as listed in `pc-names.csv` (after restart) | ✔ | ✔ |

\* These use Windows policies. Windows 11 Home may ignore some of them. That is harmless: nothing breaks, the setting just has no effect.

**What it does NOT change:** Defender, Firewall (unless you switch on `EnablePrivateFirewall`), Windows Update services, network, audio, USB, printing,
Windows Search, SysMain, startup apps. Startup apps are only *listed* in the log for you to review.

**What it checks (read-only):** Defender, Firewall, Windows Update services, old "tweak" settings that block
updates, the firewall rules that let PCs share updates on the LAN, whether this Windows version still gets
security updates, how long ago the last update was installed, whether Windows management (WMI) is damaged,
whether another PC in the inventory has the same name, the WMI repository (`winmgmt /verifyrepository`),
AnyDesk (starts with Windows? same AnyDesk ID as another PC?), and accounts with administrator rights.
Problems show as yellow `WARN` lines. It reports them but does not change them.

**Optional clean-up (all OFF by default, switch on in SETTINGS):**

| Setting | What it does | Undo? |
|---|---|---|
| `RemoveGameApps` | Removes the TikTok and Roblox **Store** apps for all users and for new accounts | ✘ cannot be undone (reinstall from the Store) |
| `UninstallFirefox` | Uninstalls Firefox installed for all users (Program Files) | ✘ cannot be undone (reinstall Firefox) |
| `EnablePrivateFirewall` | Turns the Windows Firewall *Private* profile back on if it is off | ✔ 2-UNDO.bat turns it off again |
| `RepairWmiRepository` | Runs `winmgmt /salvagerepository` if the WMI check finds damage | ✘ (it is a repair) |

## PC names (pc-names.csv)

PCs copied from one disk image often all have the same name. The kit can give each PC its own name.

1. Run the kit once on all PCs. `logs\inventory.csv` then shows each PC's serial number (column `HardwareId`;
   on Dell PCs it is the *Service Tag* on the sticker).
2. Open `pc-names.csv` (next to the `.bat` files) in Notepad or Excel and add one line per PC:
   ```
   Serial,NewName
   7XK2LM3,LAB-01
   9QP4RT1,LAB-02
   ```
3. Run `1-OPTIMIZE.bat` again on each PC and restart. The PC gets its name from the list.

Rules (checked before anything is changed; a mistake stops the run): a name has 1–15 letters, digits or `-`,
is not only digits, and does not start or end with `-`. Every serial and every name may appear only once.

- **Not in the list yet?** With `AskNameIfMissing = $true` the script asks on screen at the start: type a
  name (for example `LAB-05`) or press Enter to keep the current one. It waits `AskNameTimeoutSeconds`
  (default 60) and then carries on without renaming, so an unattended run never hangs. A typed name is added to
  `pc-names.csv`, so the next run does not ask again.
- **Teacher PC:** a PC whose name is in `$NoBlockingOn` is only renamed if it is in the list. If you rename it,
  put the new name in `$NoBlockingOn` too.
- **Undo:** `2-UNDO.bat` puts back the old name (unless someone renamed the PC again by hand since then).
- PCs in a domain are not renamed (that needs a domain administrator).
- To switch renaming off: `RenamePCs = $false`.

## Website blocking (Edge, Chrome and Firefox)

| What | How |
|---|---|
| YouTube, TikTok, Roblox, game sites | Edge/Chrome block list (`$BlockedSites` in `Optimize.ps1`). `youtube.com` also blocks `www.`, `m.`, and so on |
| 18+ (adult) sites, malware | The browsers use the free **Cloudflare Family** DNS filter (`FamilyDns` setting) |
| Adult search results | Google and Bing SafeSearch are forced on |
| Hiding history | InPrivate / Incognito windows are turned off |
| VPN/proxy tricks | Extensions can't be installed, and common proxy/VPN sites and other browser downloads are blocked |
| Built-in browser games | Edge "Surf" game and Chrome dinosaur game off |

**To change the list:** edit `$BlockedSites` in `scripts\Optimize.ps1` (one site in quotes, comma between),
then run `1-OPTIMIZE.bat` again on each PC. A shorter list removes the old extra entries automatically.

**Teacher PC:** put its name in `$NoBlockingOn` (default `'TEACHER-PC'`), so YouTube still works there for lessons.
To see a PC's name: Settings > System > About.

**Check after the first run:** open `edge://policy`, `chrome://policy` and, in Firefox, `about:policies`. The settings should be listed. Then try youtube.com,
which should show "blocked by your organization".

**Limits (important):**
- **Edge, Chrome and Firefox** are controlled (`BlockFirefox` setting). In Firefox, SafeSearch is not forced and
  add-ons that are already installed stay (new ones are blocked; language packs and dictionaries still work).
  Uninstall Firefox if you don't need it. The log shows a yellow warning if it finds Brave, Opera, Vivaldi or
  Roblox on a PC. **Uninstall them.** With standard student accounts, students can't install most programs again.
- The **Roblox/TikTok apps** (not the websites) are not blocked by the browser settings. The log warns if they are installed.
  To block apps and **phones on the school Wi-Fi**, use a filter on the router as well (AdGuard Home, Pi-hole or NextDNS).
- If the Cloudflare Family server can't be reached, **Edge and Chrome open no websites**. The log checks this and
  shows a warning. If your network blocks it, set `FamilyDns = ''`, run UNDO, then OPTIMIZE again.

## Before you start (one time)

1. Open `scripts\Optimize.ps1` in Notepad and check the **SETTINGS** block:
   - `SchoolStartHour` / `SchoolEndHour`: lesson times, in Cambodia time
   - `DisableOneDrive`: `$true` = OneDrive cannot run. Use `$false` if your school uses OneDrive
   - `$BlockedSites` and `$NoBlockingOn`: see *Website blocking* above
   - `RenamePCs` and `pc-names.csv`: see *PC names* above
   - `TargetWindowsVersion`: the Windows version to move to (default `25H2`), `''` = don't set
   - Optional clean-up settings: all `$false` by default
   - The script checks these values and stops **before changing anything** if one is wrong.
2. Copy the whole folder to a USB stick. If you downloaded it as a ZIP: right-click the ZIP >
   Properties > **Unblock** *before* you extract it.

## Rollout

1. **Test on 2 PCs**: your weakest PC and one good PC. Double-click `1-OPTIMIZE.bat`, click **Yes**, wait,
   **restart**. Use each PC for a day and go through the *Test checklist* below.
2. **Then 5 PCs.** Look in `logs\` on the USB stick for red `ERROR` lines.
3. **Then the rest.**

If something breaks: double-click `2-UNDO.bat` on that PC and restart.

### Test checklist (print this page)

PC name / serial: ____________________   Date: ____________   Tested by: ____________________

**After 1-OPTIMIZE.bat and a restart**

| ✓ | Check | Expected |
|:-:|---|---|
| ☐ | Log on the USB stick (`logs\..._optimize_....txt`) | Last line green: *Finished: no errors*. Read every yellow `WARN` line |
| ☐ | PC name (Settings > System > About) | The name from `pc-names.csv` |
| ☐ | Student account signs in | Desktop appears normally |
| ☐ | Time and date (bottom right) | Correct, Cambodia time |
| ☐ | Edge: open `youtube.com` | *Blocked by your organization* |
| ☐ | Chrome: open `youtube.com` (if installed) | Blocked |
| ☐ | Firefox: open `youtube.com` (if installed) | Blocked page; `about:policies` lists *WebsiteFilter* |
| ☐ | Edge: open a normal site (school site, Google) | Opens |
| ☐ | Google search for something adult | SafeSearch on, no explicit results |
| ☐ | Edge: Ctrl+Shift+N | No InPrivate window |
| ☐ | `edge://policy` | Policies listed, no errors |
| ☐ | Microsoft Office: open Word, type, save | Works |
| ☐ | Sound: play a video from the PC | Sound works |
| ☐ | USB stick: plug in, open a file | Works |
| ☐ | Printer: print a test page | Prints |
| ☐ | Class software (each program you use) | Starts and works |
| ☐ | Settings > Windows Update | No errors; "managed by your organization" is normal |
| ☐ | Use the PC for one school day | Not slower, no new problems |

**Undo test (on ONE PC)**

| ✓ | Check | Expected |
|:-:|---|---|
| ☐ | Run `2-UNDO.bat`, restart | Log: *Undo finished* (green) |
| ☐ | PC name | Old name back (if it was renamed) |
| ☐ | Edge: `youtube.com` | Opens again |
| ☐ | Run `1-OPTIMIZE.bat` again, restart | Everything blocked/optimized again |

Problems / notes: ______________________________________________________________

### The logs folder (on the USB stick)

| File | Content |
|---|---|
| `inventory.csv` | One row per PC: model, RAM, HDD/SSD, free space, Windows version, last update date, old time zone. Open it in Excel and upgrade the worst PCs first |
| `PCNAME_SERIAL_optimize_....txt` | Full log of each run. `SERIAL` is the PC's serial number (Dell service tag) |
| `PCNAME_SERIAL_backup.json` | Spare copy of the backup. Undo uses it if the backup on the PC is lost, but only on the PC with that serial number |
| `inventory_PCNAME_SERIAL.csv` | Each PC's own inventory row (combined into `inventory.csv`) |

**Cloned PCs with the same name.** If the PCs were copied from one disk image, they may all have the same name
(for example `DESKTOP-1FVDPN7`). The kit tells them apart by serial number, so no file is overwritten, and the log
warns when it sees the same name on different hardware. Give each PC its own name (Settings > System > About >
*Rename this PC*, for example `LAB-01`, `LAB-02`), because same names also cause network and sharing problems.
Old spare backups named `PCNAME_backup.json` (from older kit versions) are not used by Undo, because they
cannot be matched to one PC.

Everything is also saved on each PC in `C:\ProgramData\SchoolPCOptimize\`. If you pull the USB stick out
too early, nothing is lost. Only the copy to the stick is missing.

### Running from a shared folder instead of USB

Share the folder from your PC (for example `\\TEACHER-PC\SchoolPC`) and open the `.bat` with that
`\\...` path. **Don't use a mapped drive letter like `Z:`**, because the administrator window cannot see it.
Several PCs can run at the same time. Each PC writes its own files.

## Good to know

- **Restart after running.** Service changes and visual effects only take full effect after a restart or sign-in.
- **Running it again is safe.** The first run's original values are kept for Undo.
- **To switch an option OFF later** (for example `DisableOneDrive` from `$true` to `$false`): run `2-UNDO.bat`
  first, change the setting, then run `1-OPTIMIZE.bat` again. Re-running alone does not remove settings
  that were already applied.
- Edge will say "*Your browser is managed by your organization*", and Windows Update will say "*Some settings
  are managed by your organization*". That is normal: it comes from the settings above.
- Sign out other users first. A profile that is in use by fast user switching cannot be updated, and the log shows an error.
- The visual-effects setting replaces the user's whole animation/effects mask with the "best performance" one.

## Tips that help more than any script

1. **SSD instead of HDD: the biggest win.** Start with the PCs that `inventory.csv` shows as `HDD`.
2. **RAM: aim for 8 GB.** Upgrade PCs with 4 GB or less first.
3. **Shut down properly** (Start > Power > *Update and shut down*). If you just switch the power off, updates
   wait and then install during lessons.
4. Once a month, leave the PCs on after school so updates finish (LAN sharing works best when many PCs are on together).
5. Students should use **standard accounts**, not administrator accounts.
6. A PC that keeps losing its time needs a new motherboard battery (CR2032).

## Testing status

`tests\Test-Kit.ps1` checks that all scripts parse in PowerShell 5.1 and contain only ASCII characters, and that the `.bat` files use
CRLF line endings. It also tests the full backup → change → re-run → undo cycle for every registry value type, plus
damaged-backup detection and the safe temp cleanup (it never follows junctions). Run it with:

```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Kit.ps1
```

It also tests browser block lists (writing, shortening on re-run, undo) and checks the real `$BlockedSites` list.
All browser policy names were checked against the installed Edge 159 and Chrome 159 program files.

It also tests the fallbacks for PCs with damaged WMI (disk/free space and the defrag task without the
`Storage`/`TaskScheduler` WMI namespaces), hardware IDs, the inventory merge with cloned PCs, Firefox block patterns
and the Windows support dates.

**Field test (Dec 2026, Dell OptiPlex 3000 lab PCs, Windows 11 Pro 23H2):** the optimize run worked on all PCs.
The logs showed these problems, now fixed: wrong disk/free-space values and a failed defrag step on a PC with damaged WMI,
cloned PCs with the same name overwriting each other's inventory row and spare backup, and Firefox not being blocked.

The self-test also runs the real `Restore.ps1` (Undo) in a sandbox, with fake rename/firewall actions and test
registry values: a normal Undo after a rename, Undo from the spare copy on the stick (found by serial number), and
refusing another PC's copy. It checks that all optional clean-up settings are off by default, the `pc-names.csv`
rules, the inventory with renamed and cloned PCs, and the AnyDesk ID check.

**Not yet tested on a real lab PC:** renaming and Undo as administrator, the 25H2 target, the WMI check, the
optional clean-up settings, the Firefox policies (check `about:policies`) and Windows 11 Home. Run the kit again
on one PC first and go through the test checklist.
