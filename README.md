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
| `tests\` | Self-tests. They need no admin rights and change nothing on the PC |
| `logs\` | Created automatically on the USB stick (see below) |

## What it changes

| Area | Change | Home | Pro |
|---|---|:-:|:-:|
| Time | Time zone **UTC+7 Cambodia** (`SE Asia Standard Time`); "set time zone automatically" off; "set time automatically" on; clock synced | ✔ | ✔ |
| Windows Update | No restarts during school hours (default 07:00–17:00). Security updates still install | ✔ | ✔ |
| Windows Update | Big yearly upgrade delayed 180 days | ✘ (Home ignores it, so it is skipped) | ✔ |
| Delivery Optimization | LAN mode: lab PCs share update downloads with each other | ✔ | ✔ |
| Power | High Performance plan | ✔ | ✔ |
| Background | Game Bar off, Edge does not run after it is closed, Widgets off, Store apps don't run in the background, OneDrive off (setting) | ✔* | ✔ |
| Cleanup | Storage Sense cleans temp files and Recycle Bin items older than 30 days, every week. **Never touches Downloads** | ✔* | ✔ |
| Services | Only 2: telemetry (DiagTrack) disabled, Maps (MapsBroker) set to Manual | ✔ | ✔ |
| Look | Best-performance visual effects for all users + new accounts. Windows no longer installs "suggested" apps for new accounts | ✔ | ✔ |
| Firewall | Turned back on for any network type where it was off (`TurnOnFirewall` setting) | ✔ | ✔ |
| Websites | Edge + Chrome + Firefox: YouTube, TikTok, Roblox, game sites, proxies/VPNs blocked; **18+ sites blocked**; no private windows; SafeSearch forced (Edge, Chrome); no new extensions. See below | ✔ | ✔ |
| Disk | Makes sure weekly defrag is on (important for HDDs) | ✔ | ✔ |
| Temp files | Deletes temp files older than 7 days | ✔ | ✔ |

\* These use Windows policies. Windows 11 Home may ignore some of them. That is harmless: nothing breaks, the setting just has no effect.

**What it does NOT change:** Defender, Windows Update services, network, audio, USB, printing,
Windows Search, SysMain, startup apps. Startup apps are only *listed* in the log for you to review.

**What it only checks and reports (yellow `WARN` lines):** Defender and the age of its virus definitions, Windows versions
that no longer get security updates, no updates for 60 days, paused updates, Windows Update services, old "tweak" settings
that block updates, remote control programs (AnyDesk, TeamViewer...), damaged WMI, and cloned PCs with the same name or SID.

## Website blocking (Edge, Chrome and Firefox)

| What | How |
|---|---|
| YouTube, TikTok, Roblox, game sites | Browser block list (`$BlockedSites` in `Optimize.ps1`). `youtube.com` also blocks `www.`, `m.`, and so on |
| 18+ (adult) sites, malware | The browsers use the free **Cloudflare Family** DNS filter (`FamilyDns` setting) |
| Adult search results | Google and Bing SafeSearch are forced on in Edge and Chrome. Firefox has no such setting, so there only the 18+ *sites* are blocked |
| Hiding history | InPrivate / Incognito / private windows are turned off |
| VPN/proxy tricks | New extensions can't be installed, and common proxy/VPN sites and other browser downloads are blocked |
| Built-in browser games | Edge "Surf" game and Chrome dinosaur game off |

**To change the list:** edit `$BlockedSites` in `scripts\Optimize.ps1` (one site in quotes, comma between),
then run `1-OPTIMIZE.bat` again on each PC. A shorter list removes the old extra entries automatically.

**Teacher PC:** put its name in `$NoBlockingOn` (default `'TEACHER-PC'`), so YouTube still works there for lessons.
To see a PC's name: Settings > System > About.

**Check after the first run:** open `edge://policy`, `chrome://policy` and (in Firefox) `about:policies`. The settings should be listed. Then try youtube.com,
which should show a "blocked" page in all three browsers.

**Limits (important):**
- Only **Edge, Chrome and Firefox** are controlled. The log shows a yellow warning if it finds Brave, Opera, Vivaldi or
  Roblox on a PC. **Uninstall them.** With standard student accounts, students can't install most programs again.
- The **Roblox/TikTok apps** (not the websites) are not blocked by the browser settings. The log warns if they are installed.
  To block apps and **phones on the school Wi-Fi**, use a filter on the router as well (AdGuard Home, Pi-hole or NextDNS).
- If the Cloudflare Family server can't be reached, **the browsers open no websites**. The log checks this and
  shows a warning. If your network blocks it, set `FamilyDns = ''`, run UNDO, then OPTIMIZE again.

## Cloned PCs: give every PC its own name first

If you copied one Windows to many PCs without Sysprep, all PCs have the **same name** (for example `DESKTOP-1FVDPN7`).
The log warns about this. Same names cause network problems and make logs hard to read.

1. On each PC: Settings > System > **Rename this PC** > `LAB-01`, `LAB-02`... > restart.
2. Run `1-OPTIMIZE.bat` again. `inventory.csv` then shows the new name. Undo still works after a rename.

Files are labelled with the PC's **serial number** (on a Dell: the Service Tag on the sticker), so cloned PCs never
overwrite each other's logs or backups, even before you rename them.

If the log also says "**cloned without Sysprep**", the PCs share one Windows SID. Microsoft says this can break sign-in to shared
folders and printers after upgrading to 24H2 or newer ([KB5070568](https://support.microsoft.com/help/5070568)).
Renaming does not fix it. The fix is a new image made with Sysprep.

## Before you start (one time)

1. Open `scripts\Optimize.ps1` in Notepad and check the **SETTINGS** block:
   - `SchoolStartHour` / `SchoolEndHour`: lesson times, in Cambodia time
   - `DisableOneDrive`: `$true` = OneDrive cannot run. Use `$false` if your school uses OneDrive
   - `$BlockedSites` and `$NoBlockingOn`: see *Website blocking* above
   - The script checks these values and stops **before changing anything** if one is wrong.
2. Copy the whole folder to a USB stick. If you downloaded it as a ZIP: right-click the ZIP >
   Properties > **Unblock** *before* you extract it.

## Rollout

1. **Test on 2 PCs**: your weakest PC and one good PC. Double-click `1-OPTIMIZE.bat`, click **Yes**, wait,
   **restart**. Use each PC for a day. Check: login, browser, Office, sound, USB stick, printer, internet,
   and your class software.
2. **Then 5 PCs.** Look in `logs\` on the USB stick for red `ERROR` lines.
3. **Then the rest.**

If something breaks: double-click `2-UNDO.bat` on that PC and restart.

### The logs folder (on the USB stick)

| File | Content |
|---|---|
| `inventory.csv` | One row per PC: model, RAM, HDD/SSD, free space, serial number, Windows version and patch level, last day of security updates, last update date, old time zone. Open it in Excel and upgrade the worst PCs first |
| `PCNAME_SERIAL_optimize_....txt` | Full log of each run |
| `PCNAME_SERIAL_backup.json` | Spare copy of the backup. Undo uses it if the backup on the PC is lost, and only on the PC with that serial number |

Everything is also saved on each PC in `C:\ProgramData\SchoolPCOptimize\`. If you pull the USB stick out
too early, nothing is lost. Only the copy to the stick is missing. Only administrators can open that folder.

### Running from a shared folder instead of USB

Share the folder from your PC (for example `\\TEACHER-PC\SchoolPC`) and open the `.bat` with that
`\\...` path. **Don't use a mapped drive letter like `Z:`**, because the administrator window cannot see it.
Several PCs can run at the same time. Each PC writes its own files.
**Give only your admin account access to this share**: anyone who can edit the scripts can control every PC that runs them.

## Good to know

- **Restart after running.** Service changes and visual effects only take full effect after a restart or sign-in.
- **Running it again is safe.** The first run's original values are kept for Undo.
- **To switch an option OFF later** (for example `DisableOneDrive` from `$true` to `$false`): run `2-UNDO.bat`
  first, change the setting, then run `1-OPTIMIZE.bat` again. Re-running alone does not remove settings
  that were already applied.
- If Undo runs on a PC where the kit turned the Firewall on, Undo turns it **off** again, as it was. Turn it on yourself in Windows Security.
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

Run both as a normal user (not as administrator):

```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Kit.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-FullRun.ps1
```

- `Test-Kit.ps1` checks the building blocks: script syntax, backup and undo of every registry value type, browser lists,
  damaged or planted backups, folder protection, safe temp cleanup, PC identification.
- `Test-FullRun.ps1` runs the real optimize and undo scripts from start to end as several cloned PCs, including one with damaged
  WMI, firewall off and defrag off. Commands that change Windows are simulated.

**Seen working on real lab PCs (Dell OptiPlex 3000, Windows 11 Pro 23H2, 19 Dec 2026, previous kit version):** the full optimize run,
the UAC prompt, and running it a second time.

**Not yet tested on a real PC:** `2-UNDO.bat`, the changes made after 19 Dec 2026 (Firefox blocking, turning the firewall on,
folder protection), browser blocking confirmed in `edge://policy` / `chrome://policy` / `about:policies`, and Windows 11 Home.
