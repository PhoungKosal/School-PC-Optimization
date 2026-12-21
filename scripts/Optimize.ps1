<#
  School PC Optimization: safe, reversible tuning for Windows 11 Home/Pro lab PCs.
  Start it with 1-OPTIMIZE.bat. Undo everything with 2-UNDO.bat.
  Safe to run more than once: the FIRST run's original values are kept for Undo.
  Security is never turned off: Defender, Firewall and Windows Update stay on.
#>

# ================= SETTINGS: change these to fit your school =================
$Config = @{
    TimeZone               = 'SE Asia Standard Time'  # UTC+7, Cambodia (Phnom Penh). '' = don't change
    SchoolStartHour        = 7       # no update restarts between these hours (24-hour clock,
    SchoolEndHour          = 17      #  1 to 18 hours apart, Cambodia time)
    DeferFeatureUpdateDays = 180     # delay the big yearly upgrade (Pro only, 0-365). Security updates still install.
    DisableOneDrive        = $true   # $true = OneDrive cannot run. Set $false if your school uses OneDrive.
    DisableWidgets         = $true   # Widgets/News panel uses a lot of RAM
    BlockBackgroundApps    = $true   # Store apps cannot run in the background
    DisableTelemetry       = $true   # turn off the DiagTrack data-collection service
    EnableStorageSense     = $true   # Windows cleans temp files + old Recycle Bin items weekly (never Downloads)
    CleanTempOlderThanDays = 7

    # ---- Website blocking in Edge + Chrome (lists below)
    BlockWebsites          = $true   # block $BlockedSites, no InPrivate/Incognito, SafeSearch forced
    FamilyDns              = 'https://family.cloudflare-dns.com/dns-query'  # blocks 18+ and malware sites. '' = off
    BlockExtensions        = $true   # students cannot add browser extensions (stops VPN/proxy extensions)
    BlockFirefox           = $true   # apply the same block list, family DNS and no-private-windows to Firefox
}

# Blocked in Edge and Chrome. "youtube.com" also blocks www.youtube.com, m.youtube.com, ...
# A path blocks only that part of a site, e.g. 'mozilla.org/firefox'.
$BlockedSites = @(
    # Video / social
    'youtube.com', 'youtu.be', 'youtube-nocookie.com', 'youtubekids.com'
    'tiktok.com', 'tiktokv.com', 'tiktokcdn.com'
    # Roblox + browser games
    'roblox.com', 'rbxcdn.com', 'now.gg'
    'poki.com', 'crazygames.com', 'friv.com', 'y8.com', 'miniclip.com', 'kizi.com'
    'coolmathgames.com', '1v1.lol', 'krunker.io', 'slither.io', 'agar.io'
    # Ways around the block: other browsers, proxies, VPNs, page-translate proxy
    'mozilla.org/firefox', 'opera.com', 'brave.com', 'vivaldi.com', 'torproject.org'
    'croxyproxy.com', 'proxysite.com', 'hide.me', 'windscribe.com', 'protonvpn.com'
    'urban-vpn.com', 'hotspotshield.com', 'touchvpn.net', 'translate.goog'
)
$AllowedSites = @()                 # exceptions to the block list (rarely needed)
$NoBlockingOn = @('TEACHER-PC')     # PC names where websites are NOT blocked (the teacher's PC)
# =============================================================================

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
$hwId = Get-HardwareId
$kitPrefix = Get-KitPrefix $hwId
Initialize-Log 'optimize' $kitPrefix

$win = Get-WindowsInfo
Write-Log "=== Optimizing $env:COMPUTERNAME - $($win.Name) $($win.Version) (build $($win.Build), $($win.EditionID)) ==="
if ($win.Build -lt 22000) { Write-Log 'This is not Windows 11. Most steps still work, but the kit is tested for Windows 11.' WARN }
if ($win.IsHome)          { Write-Log 'Windows 11 HOME: the feature-update delay is skipped (Home ignores it). Everything else is applied.' WARN }
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    Write-Log 'Running in 32-bit PowerShell: some checks may fail. Start the kit with 1-OPTIMIZE.bat.' WARN
}

$kitOk = Test-KitWritable
if (-not $kitOk) { Write-Log "Cannot write to $KitLogDir (USB read-only or full?). Logs stay on this PC in $StateDir\logs." WARN }

# ---- Settings check: stop before changing anything if a setting is wrong.
$bad = @()
foreach ($n in 'SchoolStartHour', 'SchoolEndHour') { if ($Config[$n] -isnot [int] -or $Config[$n] -lt 0 -or $Config[$n] -gt 23) { $bad += "$n must be 0-23" } }
$activeSpan = ($Config.SchoolEndHour - $Config.SchoolStartHour + 24) % 24
if ($activeSpan -lt 1 -or $activeSpan -gt 18) { $bad += 'SchoolStartHour and SchoolEndHour must be 1 to 18 hours apart' }
if ($Config.DeferFeatureUpdateDays -lt 0 -or $Config.DeferFeatureUpdateDays -gt 365) { $bad += 'DeferFeatureUpdateDays must be 0-365' }
if ($Config.TimeZone) { try { $null = [TimeZoneInfo]::FindSystemTimeZoneById($Config.TimeZone) } catch { $bad += "TimeZone '$($Config.TimeZone)' is not a Windows time zone ID" } }
if ($Config.FamilyDns -and $Config.FamilyDns -notmatch '^https://[^/\s]+/\S*$') { $bad += 'FamilyDns must look like https://server/dns-query (or be empty)' }
foreach ($site in @($BlockedSites) + @($AllowedSites)) { if ("$site" -match '\s|^https?://') { $bad += "Site '$site': write it without spaces or http://, like 'youtube.com'" } }
$blockHere = $Config.BlockWebsites -and (@($NoBlockingOn) -notcontains $env:COMPUTERNAME)
if ($bad) { foreach ($b in $bad) { Write-Log "SETTINGS ERROR: $b" ERROR }; Write-Log 'Nothing was changed. Fix the SETTINGS block in Optimize.ps1.' ERROR; $null = Copy-ToKit $script:LogFile; exit 2 }

# ---- Backup: a damaged backup means we no longer know the original values. Stop.
try { Read-Backup } catch {
    Write-Log "The backup file is damaged: $BackupFile ($($_.Exception.Message))" ERROR
    Write-Log "Nothing was changed. A copy may be on the USB stick: logs\$($kitPrefix)_backup.json - copy it to $BackupFile, or delete the damaged file to start fresh." ERROR
    $null = Copy-ToKit $script:LogFile
    exit 3
}
if ($script:State.Registry.Count -gt 0) { Write-Log "Earlier run found (backup from $($script:State.Created)). Original values are kept." }
if ($script:State.HardwareId -and $script:State.HardwareId -ne $hwId) {
    # The Windows disk was cloned from another PC after that PC was optimized.
    Write-Log "The backup was made on other hardware ($($script:State.HardwareId)); this disk was probably cloned. Its original values are kept." WARN
}
$script:State.HardwareId = $hwId
Write-Log "PC hardware ID (serial number): $hwId"

$inventoryFile = Join-Path $StateDir "inventory_$($env:COMPUTERNAME).csv"
$script:LastUpdate = $null

try {
    # ------------------------------------------------------------------ read-only checks
    Invoke-Step 'Record hardware inventory' {
        $cs   = Get-CimInstance Win32_ComputerSystem
        $cpu  = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        $ram  = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        $disk = Get-SystemDiskInfo
        $lastUpdate = ''
        try {
            $hf = Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
            if ($hf) { $lastUpdate = $hf.InstalledOn.ToString('yyyy-MM-dd'); $script:LastUpdate = $hf.InstalledOn }
        } catch { }
        $supportEnd = Get-WindowsSupportEnd $win.Version $win.EditionID
        $row = [pscustomobject][ordered]@{
            Computer       = $env:COMPUTERNAME
            HardwareId     = $hwId
            Model          = ("$($cs.Manufacturer) $($cs.Model)").Trim()
            Windows        = $win.Name
            Edition        = $win.EditionID
            Version        = $win.Version
            Build          = $win.Build
            SupportEnds    = if ($supportEnd) { $supportEnd.ToString('yyyy-MM-dd') } else { '' }
            CPU            = "$cpu".Trim()
            RAM_GB         = $ram
            DiskType       = $disk.Type
            DiskModel      = $disk.Model
            DiskSizeGB     = if ($null -ne $disk.SizeGB) { $disk.SizeGB } else { '' }
            FreeGB_C       = if ($null -ne $disk.FreeGB) { $disk.FreeGB } else { '' }
            LastUpdate     = $lastUpdate
            TimeZoneBefore = (Get-TimeZone).Id
            CheckedOn      = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        }
        $row | Export-Csv -Path $inventoryFile -NoTypeInformation -Encoding UTF8
        $free = if ($null -ne $disk.FreeGB) { "$($disk.FreeGB) GB" } else { 'unknown' }
        Write-Log "  $($row.Model) | RAM $ram GB | disk $($disk.Type) $($disk.Model) | C: free $free | last update $lastUpdate"
        if ($ram -lt 4) { Write-Log '  Less than 4 GB RAM: upgrade RAM on this PC first.' WARN }
        if ($null -ne $disk.FreeGB -and $disk.FreeGB -lt 20) { Write-Log '  Less than 20 GB free on C: - Windows updates may fail.' WARN }
        if ($null -eq $disk.FreeGB) { Write-Log '  could not read free space on C:' WARN }
        if ($disk.Type -eq 'HDD') { Write-Log '  TIP: this PC has a hard disk (HDD). Changing it to an SSD is the biggest speed-up.' }
    }

    Invoke-Step 'Check security and update health (read-only, nothing changed)' {
        $supportEnd = Get-WindowsSupportEnd $win.Version $win.EditionID
        if ($supportEnd -and (Get-Date) -gt $supportEnd) {
            Write-Log "  Windows 11 $($win.Version) $($win.EditionID) gets NO security updates since $($supportEnd.ToString('yyyy-MM-dd')). Upgrade it: Settings > Windows Update (or the Windows 11 Installation Assistant)." WARN
        } elseif ($supportEnd -and (Get-Date).AddDays(90) -gt $supportEnd) {
            Write-Log "  Windows 11 $($win.Version) security updates end on $($supportEnd.ToString('yyyy-MM-dd')). Plan the upgrade." WARN
        }
        if ($script:LastUpdate) {
            $days = [int]((Get-Date) - $script:LastUpdate).TotalDays
            if ($days -gt 60) { Write-Log "  Last Windows update was installed $days days ago ($($script:LastUpdate.ToString('yyyy-MM-dd'))). Check Settings > Windows Update." WARN }
        }
        $wmiBad = @()
        foreach ($c in @(@('root/Microsoft/Windows/Storage', 'MSFT_Volume'), @('root/Microsoft/Windows/TaskScheduler', 'MSFT_ScheduledTask'))) {
            if (-not (Test-WmiClass $c[0] $c[1])) { $wmiBad += $c[0] }
        }
        if ($wmiBad) {
            Write-Log "  Windows management (WMI) is damaged on this PC: $($wmiBad -join ', '). The kit uses other methods. To repair: in an admin window run 'winmgmt /verifyrepository' (if it says inconsistent: 'winmgmt /salvagerepository'), then restart." WARN
        }
        try {
            $mp = Get-MpComputerStatus -ErrorAction Stop
            if ($mp.AMRunningMode -and $mp.AMRunningMode -ne 'Normal') { Write-Log "  Defender is in '$($mp.AMRunningMode)' - another antivirus is protecting this PC" }
            elseif (-not $mp.RealTimeProtectionEnabled) { Write-Log '  Defender real-time protection is OFF - turn it on in Windows Security' WARN }
            else { Write-Log '  Defender: on' }
        } catch {
            $av = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue | ForEach-Object { $_.displayName })
            if ($av) { Write-Log "  Antivirus: $($av -join ', ')" } else { Write-Log '  No antivirus found!' WARN }
        }
        foreach ($fw in @(Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
            if ("$($fw.Enabled)" -ne 'True') { Write-Log "  Firewall '$($fw.Name)' profile is OFF" WARN }
        }
        foreach ($svc in 'wuauserv', 'UsoSvc', 'BITS', 'DoSvc', 'CryptSvc', 'WaaSMedicSvc', 'WinDefend', 'mpssvc') {
            $sk = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc"
            if ((Test-Path $sk) -and (Get-ItemProperty $sk).Start -eq 4) { Write-Log "  Service $svc is DISABLED - Windows Update/security will not work properly" WARN }
        }
        $wuPol = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
        $auPol = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue
        if ($auPol.NoAutoUpdate -eq 1)                               { Write-Log '  Policy NoAutoUpdate=1: automatic updates are turned OFF by an old tweak' WARN }
        if ($wuPol.DisableWindowsUpdateAccess -eq 1)                 { Write-Log '  Policy DisableWindowsUpdateAccess=1: Windows Update is blocked' WARN }
        if ($wuPol.DoNotConnectToWindowsUpdateInternetLocations -eq 1) { Write-Log '  Policy blocks Windows Update internet servers' WARN }
        if ($wuPol.WUServer)                                         { Write-Log "  Updates come from a WSUS server: $($wuPol.WUServer)" }
        foreach ($rule in 'DeliveryOptimization-TCP-In', 'DeliveryOptimization-UDP-In') {
            $r = Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue
            if ($r -and "$($r.Enabled)" -ne 'True') { Write-Log "  Firewall rule $rule is off - PCs cannot share updates on the LAN" WARN }
        }
    }

    # ------------------------------------------------------------------ time
    if ($Config.TimeZone) {
        Invoke-Step "Time zone ($($Config.TimeZone)) and correct clock" {
            $tz = Get-TimeZone
            if (-not $script:State.TimeZone) { $script:State.TimeZone = $tz.Id; Save-Backup }
            if ($tz.Id -ne $Config.TimeZone) {
                Set-TimeZone -Id $Config.TimeZone -ErrorAction Stop
                Write-Log "  changed from '$($tz.Id)' to '$($Config.TimeZone)'" WARN
            } else { Write-Log '  already correct' }
            # "Set time zone automatically" could change it again by location: keep it off.
            Set-ServiceStart 'tzautoupdate' 'Disabled'
            # "Set time automatically" must be on, or the clock drifts (dead CMOS battery).
            $tp = 'SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
            $reload = $false
            if ((Get-ItemProperty "HKLM:\$tp" -ErrorAction SilentlyContinue).Type -eq 'NoSync') {
                Set-Policy $tp 'Type' 'NTP' 'String'; $reload = $true
                Write-Log '  "Set time automatically" was off - turned on'
            }
            if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time').Start -eq 4) { Set-ServiceStart 'W32Time' 'Manual' }
            Start-Service W32Time -ErrorAction SilentlyContinue
            if ($reload) { $null = w32tm /config /update 2>&1 }
            $synced = $false
            $before = Get-Date; $sw = [Diagnostics.Stopwatch]::StartNew()
            for ($i = 0; $i -lt 2 -and -not $synced; $i++) {
                $null = w32tm /resync /rediscover 2>&1
                $synced = ($LASTEXITCODE -eq 0)
                if (-not $synced) { Start-Sleep -Seconds 3 }
            }
            # How far the clock jumped (times in this log jump by the same amount).
            $drift = ((Get-Date) - $before - $sw.Elapsed).TotalSeconds
            if ($synced -and [math]::Abs($drift) -ge 60) {
                $dir = if ($drift -lt 0) { 'fast' } else { 'slow' }
                Write-Log ('  PC clock was {0:N0} minute(s) {1} - corrected. If this keeps happening, replace the CMOS battery.' -f ([math]::Abs($drift) / 60), $dir)
            }
            if ($synced) { Write-Log "  clock synced: $(Get-Date -Format 'yyyy-MM-dd HH:mm')" }
            else { Write-Log "  could not sync the clock (no internet?). PC time is $(Get-Date -Format 'yyyy-MM-dd HH:mm') - check it." WARN }
        }
    }

    # ------------------------------------------------------------------ updates
    Invoke-Step 'Windows Update: no restarts during school hours' {
        $s = $Config.SchoolStartHour; $e = $Config.SchoolEndHour
        # Policy: honored by Pro/Education.
        $wu = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        Set-Policy $wu 'SetActiveHours'   1
        Set-Policy $wu 'ActiveHoursStart' $s
        Set-Policy $wu 'ActiveHoursEnd'   $e
        if (-not $win.IsHome) {
            Set-Policy $wu 'DeferFeatureUpdates' 1
            Set-Policy $wu 'DeferFeatureUpdatesPeriodInDays' $Config.DeferFeatureUpdateDays
            Write-Log "  big yearly upgrade delayed $($Config.DeferFeatureUpdateDays) days (security updates are NOT delayed)"
        }
        # Normal "Active hours" setting: works on every edition, including Home.
        $ux = 'SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
        Set-Policy $ux 'ActiveHoursStart'      $s
        Set-Policy $ux 'ActiveHoursEnd'        $e
        Set-Policy $ux 'SmartActiveHoursState' 0     # don't let Windows "adjust automatically"
        Write-Log "  no update restarts ${s}:00-${e}:00"
    }

    Invoke-Step 'Delivery Optimization: lab PCs share updates on the LAN' {
        Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 1
        Restart-Service DoSvc -Force -ErrorAction SilentlyContinue   # read the new setting now
    }

    # ------------------------------------------------------------------ performance
    Invoke-Step 'Power plan: High Performance' {
        $guidRx = '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'
        $cur = [regex]::Match((powercfg /getactivescheme | Out-String), $guidRx).Value
        if (-not $script:State.PowerScheme -and $cur) { $script:State.PowerScheme = $cur; Save-Backup }
        $hp   = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        $list = powercfg /list | Out-String
        $target = $hp
        if ($list -notmatch $hp) {
            # Hidden on some PCs. Re-use the copy from an earlier run instead of making another one.
            if ($script:State.CreatedPowerScheme -and $list -match $script:State.CreatedPowerScheme) {
                $target = $script:State.CreatedPowerScheme
            } else {
                $target = [regex]::Match((powercfg -duplicatescheme $hp 2>&1 | Out-String), $guidRx).Value
                if (-not $target) { throw 'High Performance plan is not available on this PC.' }
                $script:State.CreatedPowerScheme = $target; Save-Backup
            }
        }
        $null = powercfg /setactive $target 2>&1
        if ($LASTEXITCODE -ne 0) { throw "powercfg /setactive failed (code $LASTEXITCODE)" }
    }

    Invoke-Step 'Turn off background extras (Game Bar, Edge background, Widgets, ...)' {
        Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
        Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled'  0
        Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
        if ($Config.DisableWidgets)      { Set-Policy 'SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 }
        if ($Config.BlockBackgroundApps) { Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2 }
        if ($Config.DisableOneDrive)     { Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 1 }
    }

    if ($Config.EnableStorageSense) {
        Invoke-Step 'Storage Sense: weekly automatic cleanup' {
            $ss = 'SOFTWARE\Policies\Microsoft\Windows\StorageSense'
            Set-Policy $ss 'AllowStorageSenseGlobal' 1
            Set-Policy $ss 'ConfigStorageSenseGlobalCadence' 7
            Set-Policy $ss 'AllowStorageSenseTemporaryFilesCleanup' 1
            Set-Policy $ss 'ConfigStorageSenseRecycleBinCleanupThreshold' 30
            Set-Policy $ss 'ConfigStorageSenseDownloadsCleanupThreshold' 0   # never touch Downloads
        }
    }

    if ($Config.BlockWebsites -and -not $blockHere) { Write-Log "--- Website blocking skipped: $env:COMPUTERNAME is listed in NoBlockingOn" }
    if ($blockHere) {
        Invoke-Step 'Website blocking in Edge + Chrome' {
            $sites = @($BlockedSites | ForEach-Object { "$_".Trim().ToLower() } | Where-Object { $_ } | Select-Object -Unique)
            $browsers = @(
                @{ Key = 'SOFTWARE\Policies\Microsoft\Edge'; Private = 'InPrivateModeAvailability' }
                @{ Key = 'SOFTWARE\Policies\Google\Chrome';  Private = 'IncognitoModeAvailability' }
            )
            foreach ($b in $browsers) {
                $k = $b.Key
                Set-PolicyList "$k\URLBlocklist" $sites
                Set-PolicyList "$k\URLAllowlist" $AllowedSites
                Set-Policy $k $b.Private 1                    # 1 = private/incognito windows not available
                Set-Policy $k 'ForceGoogleSafeSearch' 1
                if ($Config.FamilyDns) {                      # family DNS inside the browser = 18+ sites blocked
                    Set-Policy $k 'DnsOverHttpsMode' 'secure' 'String'
                    Set-Policy $k 'DnsOverHttpsTemplates' $Config.FamilyDns 'String'
                }
                if ($Config.BlockExtensions) { Set-PolicyList "$k\ExtensionInstallBlocklist" @('*') }
            }
            Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'ForceBingSafeSearch' 2   # 2 = strict
            Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'AllowSurfGame' 0         # built-in Edge game
            Set-Policy 'SOFTWARE\Policies\Google\Chrome'  'AllowDinosaurEasterEgg' 0 # built-in Chrome game

            # Firefox (found on the lab PCs): same block list through Firefox's own policies.
            # Written even if Firefox is not installed yet, so a later install is covered too.
            if ($Config.BlockFirefox) {
                $ff = 'SOFTWARE\Policies\Mozilla\Firefox'
                Set-PolicyList "$ff\WebsiteFilter\Block"      @($sites | ForEach-Object { ConvertTo-FirefoxPattern $_ })
                Set-PolicyList "$ff\WebsiteFilter\Exceptions" @($AllowedSites | ForEach-Object { ConvertTo-FirefoxPattern $_ })
                Set-Policy $ff 'DisablePrivateBrowsing' 1              # older Firefox
                Set-Policy $ff 'PrivateBrowsingModeAvailability' 1     # newer Firefox: 1 = no private windows
                if ($Config.FamilyDns) {
                    Set-Policy "$ff\DNSOverHTTPS" 'Enabled' 1
                    Set-Policy "$ff\DNSOverHTTPS" 'ProviderURL' $Config.FamilyDns 'String'
                    Set-Policy "$ff\DNSOverHTTPS" 'Locked' 1
                }
                if ($Config.BlockExtensions) {
                    # New add-ons cannot be installed; themes, dictionaries and language packs still can.
                    # NOT "installation_mode":"blocked": that would also delete installed language packs.
                    Set-Policy $ff 'ExtensionSettings' ([string[]]'{"*":{"installation_mode":"allowed","allowed_types":["theme","dictionary","locale"]}}') 'MultiString'
                }
            }
            $adult = if ($Config.FamilyDns) { '18+ sites blocked by family DNS' } else { '18+ filter OFF' }
            $which = if ($Config.BlockFirefox) { 'Edge, Chrome, Firefox' } else { 'Edge, Chrome' }
            Write-Log "  $($sites.Count) sites blocked in $which; $adult; private windows off; SafeSearch forced (Edge/Chrome)"
            Write-Log '  Takes effect when the browser is reopened. Check on the PC: edge://policy, chrome://policy, about:policies (Firefox)'
        }

        Invoke-Step 'Look for other browsers and game apps (read-only)' {
            $found = @()
            $machine = @("$env:ProgramFiles\Mozilla Firefox\firefox.exe", "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe",
                         "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe", "$env:ProgramFiles\Opera\opera.exe")
            $perUser = @('AppData\Local\Mozilla Firefox\firefox.exe', 'AppData\Local\Programs\Opera\opera.exe',
                         'AppData\Local\Programs\Opera GX\opera.exe', 'AppData\Local\BraveSoftware\Brave-Browser\Application\brave.exe',
                         'AppData\Local\Vivaldi\Application\vivaldi.exe', 'AppData\Local\Roblox\Versions')
            foreach ($p in $machine) { if (Test-Path -LiteralPath $p) { $found += $p } }
            foreach ($prof in Get-UserProfiles) {
                foreach ($rel in $perUser) { $p = Join-Path $prof.Path $rel; if (Test-Path -LiteralPath $p) { $found += $p } }
            }
            try {
                $found += @(Get-AppxPackage -AllUsers -ErrorAction Stop | Where-Object { $_.Name -match 'Roblox|TikTok' } |
                            ForEach-Object { "Store app $($_.Name)" } | Select-Object -Unique)
            } catch { }
            foreach ($f in $found) {
                if ($Config.BlockFirefox -and $f -like '*firefox.exe') {
                    Write-Log "  found: $f - website blocking is applied to it by Firefox policy (SafeSearch is not forced there). Uninstall it if it is not needed."
                } else {
                    Write-Log "  found: $f - NOT controlled by the website blocking. Uninstall it." WARN
                }
            }
            if (-not $found) { Write-Log '  none found' }
        }
    }

    Invoke-Step 'Services: only 2 safe changes' {
        if ($Config.DisableTelemetry) {
            Set-ServiceStart 'DiagTrack' 'Disabled'
            Stop-Service DiagTrack -Force -ErrorAction SilentlyContinue
        }
        Set-ServiceStart 'MapsBroker' 'Manual'     # offline maps: starts only when needed
    }

    Invoke-Step 'Visual effects + no auto-installed "suggested" apps (all profiles + new accounts)' {
        $hives = @(Mount-UserHives)
        try {
            foreach ($h in $hives) {
                if ($h.Failed) { continue }
                $u = @{ Scope = "USER:$($h.Id)"; Root = $h.Root }
                $fx = 'Software\Microsoft\Windows\CurrentVersion\Explorer'
                Set-RegValue @u -Key "$fx\VisualEffects" -Name 'VisualFXSetting' -Value 3
                Set-RegValue @u -Key 'Control Panel\Desktop' -Name 'UserPreferencesMask' -Type 'Binary' `
                             -Value ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00))
                Set-RegValue @u -Key 'Control Panel\Desktop\WindowMetrics' -Name 'MinAnimate' -Value '0' -Type 'String'
                Set-RegValue @u -Key "$fx\Advanced" -Name 'TaskbarAnimations' -Value 0
                Set-RegValue @u -Key 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 0
                $cdm = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
                Set-RegValue @u -Key $cdm -Name 'SilentInstalledAppsEnabled'   -Value 0
                Set-RegValue @u -Key $cdm -Name 'SystemPaneSuggestionsEnabled' -Value 0
                Set-RegValue @u -Key $cdm -Name 'SoftLandingEnabled'           -Value 0
                Write-Log "  applied to profile: $($h.Label)"
            }
        } finally { Dismount-UserHives $hives }
        if (@($hives | Where-Object { $_.Failed }).Count) { throw 'some profiles could not be opened (see above)' }
    }

    Invoke-Step 'Keep weekly disk optimization (defrag) on' {
        # Task Scheduler COM API, not Get-ScheduledTask: that needs WMI, which is damaged on some PCs.
        $t = Get-DefragTask
        if (-not $t.Enabled) {
            $t.Enabled = $true
            if (-not (Get-DefragTask).Enabled) { throw 'could not turn the task on' }
            Write-Log '  was off - turned on'
        } else { Write-Log '  already on' }
    }

    Invoke-Step "Delete temp files older than $($Config.CleanTempOlderThanDays) days" {
        $cutoff  = (Get-Date).AddDays(-$Config.CleanTempOlderThanDays)
        $folders = @("$env:SystemRoot\Temp") + @(Get-UserProfiles | ForEach-Object { Join-Path $_.Path 'AppData\Local\Temp' })
        $freed = [long]0
        foreach ($f in $folders) { $freed += Remove-OldFiles -Root $f -Cutoff $cutoff }
        Write-Log ('  freed {0:N0} MB' -f ($freed / 1MB))
    }

    Invoke-Step 'List startup programs (review them yourself)' {
        Get-CimInstance Win32_StartupCommand | Sort-Object Name | ForEach-Object {
            Write-Log ('  {0}  [{1}]  {2}' -f $_.Name, $_.User, $_.Command)
        }
        Write-Log '  Nothing changed here. To turn one off: Task Manager > Startup apps.'
    }

    # ------------------------------------------------------------------ verify
    Invoke-Step 'Verify the result' {
        if ($Config.TimeZone) {
            $now = (Get-TimeZone).Id
            if ($now -eq $Config.TimeZone) { Write-Log "  time zone: $now" } else { Write-Log "  time zone is $now, expected $($Config.TimeZone)" WARN }
        }
        try {
            $do = Get-DOConfig -ErrorAction Stop
            Write-Log "  Delivery Optimization mode: $($do.DownloadMode) (set by $($do.DownloadModeProvider))"
            if ("$($do.DownloadMode)" -ne 'Lan') { Write-Log '  Delivery Optimization is not in LAN mode yet - check again after restart' WARN }
        } catch {
            # Status unreadable (damaged WMI or older build): at least check that the policy is set.
            $dm = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' -ErrorAction SilentlyContinue).DODownloadMode
            if ($dm -eq 1) { Write-Log '  Delivery Optimization policy: LAN (status could not be read; this is normal on some PCs)' }
            else { Write-Log "  Delivery Optimization policy is '$dm', expected 1 (LAN)" WARN }
        }
        $ah = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' -ErrorAction SilentlyContinue
        Write-Log "  active hours: $($ah.ActiveHoursStart):00-$($ah.ActiveHoursEnd):00"
        $mp = Get-MpComputerStatus -ErrorAction SilentlyContinue
        if ($mp -and $mp.AMRunningMode -eq 'Normal' -and -not $mp.RealTimeProtectionEnabled) { Write-Log '  Defender real-time protection is OFF' WARN }
        if ($blockHere -and $Config.FamilyDns) {
            # Browsers in "secure" DNS mode open NO websites if this server cannot be reached.
            $dohHost = ([uri]$Config.FamilyDns).Host
            $tcp = New-Object Net.Sockets.TcpClient
            try { $reach = $tcp.ConnectAsync($dohHost, 443).Wait(4000) -and $tcp.Connected } catch { $reach = $false } finally { $tcp.Close() }
            if ($reach) { Write-Log "  family DNS server reachable: $dohHost" }
            else { Write-Log "  CANNOT reach $dohHost - Edge/Chrome will not open websites! Check the internet. If your network blocks it: set FamilyDns = '' then run UNDO and OPTIMIZE again." WARN }
        }
    }
}
finally {
    try { Save-Backup } catch { Write-Log "Could not save backup: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

# ---- Copy results to the USB stick / shared folder
if ($kitOk) {
    # File names include the hardware ID: cloned PCs with the same name must not overwrite each other.
    $copiedBackup    = Copy-ToKit $BackupFile "$($kitPrefix)_backup.json"
    $copiedInventory = Copy-ToKit $inventoryFile "inventory_$kitPrefix.csv"
    $copied = $copiedBackup -and $copiedInventory
    # Rebuild the combined inventory from every PC's own file (safe when several PCs run at once).
    try {
        $files = @(Get-ChildItem -Path $KitLogDir -Filter 'inventory_*.csv' -ErrorAction Stop | ForEach-Object { $_.FullName })
        $all   = @(Merge-Inventory $files)
        $twins = @(Find-SameNamePCs $all $env:COMPUTERNAME $hwId)
        if ($twins) {
            Write-Log "Other PC(s) with the SAME name '$env:COMPUTERNAME' found in the inventory (hardware ID $($twins -join ', ')). Same names cause network problems: give each PC its own name (Settings > System > About > Rename this PC)." WARN
        }
        if ($all.Count) { $all | Export-Csv (Join-Path $KitLogDir 'inventory.csv') -NoTypeInformation -Encoding UTF8 -ErrorAction Stop }
    } catch { Write-Log 'Could not update logs\inventory.csv (is it open in Excel?). It is rebuilt on the next run.' WARN }
    if (-not $copied) { Write-Log "Could not copy results to $KitLogDir. They are on this PC in $StateDir." WARN }
}

if ($script:Failures -eq 0) { Write-Log "=== Finished: no errors, $($script:Warnings) warning(s). RESTART this PC to apply everything. ===" OK }
else { Write-Log "=== Finished with $($script:Failures) error(s) and $($script:Warnings) warning(s) - read the red lines. RESTART this PC. ===" ERROR }
Write-Log "Log on this PC: $script:LogFile"
if ($kitOk -and -not (Copy-ToKit $script:LogFile)) { Write-Host "Could not copy the log to $KitLogDir" -ForegroundColor Yellow }
if ($script:Failures -gt 0) { exit 1 }
exit 0
