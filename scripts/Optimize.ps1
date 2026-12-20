<#
  School PC Optimization: safe, reversible tuning for Windows 11 Home/Pro lab PCs.
  Start it with 1-OPTIMIZE.bat. Undo everything with 2-UNDO.bat.
  Safe to run more than once: the FIRST run's original values are kept for Undo.
  Optimizing never turns security off: Defender, Firewall and Windows Update stay on.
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
    TurnOnFirewall         = $true   # turn Windows Firewall back on if someone turned it off

    # ---- Website blocking in Edge + Chrome + Firefox (lists below)
    BlockWebsites          = $true   # block $BlockedSites, no InPrivate/Incognito, SafeSearch forced
    FamilyDns              = 'https://family.cloudflare-dns.com/dns-query'  # blocks 18+ and malware sites. '' = off
    BlockExtensions        = $true   # students cannot add browser extensions (stops VPN/proxy extensions)
}

# Blocked in Edge, Chrome and Firefox. "youtube.com" also blocks www.youtube.com, m.youtube.com, ...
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
$protectError = $null
try { Protect-Folder $StateDir } catch { $protectError = $_.Exception.Message }
Initialize-Log 'optimize'

$win = Get-WindowsInfo
Write-Log "=== Optimizing $env:COMPUTERNAME (serial $(Get-PcId)) - $($win.Name) $($win.Version) (build $($win.Patch), $($win.EditionID)) ==="
if ($protectError) { Write-Log "Could not protect $StateDir from changes by students: $protectError" WARN }
if ($win.Build -lt 22000) { Write-Log 'This is not Windows 11. Most steps still work, but the kit is tested for Windows 11.' WARN }
if ($win.IsHome)          { Write-Log 'Windows 11 HOME: the feature-update delay is skipped (Home ignores it). Everything else is applied.' WARN }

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
try { Assert-TrustedOwner $BackupFile; Read-Backup } catch {
    Write-Log "The backup file cannot be used: $BackupFile ($($_.Exception.Message))" ERROR
    $spare = Find-KitBackup
    if ($spare) { Write-Log "Nothing was changed. Delete that file, then run 2-UNDO.bat: it will use this PC's copy on the USB stick ($(Split-Path $spare -Leaf))." ERROR }
    else        { Write-Log 'Nothing was changed. No copy for this PC is on the USB stick. Delete that file to start fresh (Undo will then not know the older values).' ERROR }
    $null = Copy-ToKit $script:LogFile
    exit 3
}
if ($script:State.Registry.Count -gt 0) { Write-Log "Earlier run found (backup from $($script:State.Created)). Original values are kept." }
$script:State.PcId     = Get-PcId              # also upgrades backups made by older kit versions
$script:State.Computer = $env:COMPUTERNAME
if (-not $script:State.TimeZone) { $script:State.TimeZone = (Get-TimeZone).Id }
Save-Backup

$inventoryFile    = Join-Path $StateDir "inventory_$(Get-PcLabel).csv"
$inventoryColumns = 'Computer', 'PcId', 'Model', 'Windows', 'Edition', 'Version', 'Build', 'SecurityUpdatesUntil', 'CPU', 'RAM_GB', 'DiskType',
                    'DiskModel', 'DiskSizeGB', 'FreeGB_C', 'LastUpdate', 'TimeZoneBefore', 'CheckedOn', 'MachineSid'
Get-ChildItem -Path $StateDir -Filter 'inventory_*.csv' | Where-Object { $_.FullName -ne $inventoryFile } | Remove-Item -Force -ErrorAction SilentlyContinue

try {
    # ------------------------------------------------------------------ time (first, so all later times in the log are right)
    if ($Config.TimeZone) {
        Invoke-Step "Time zone ($($Config.TimeZone)) and correct clock" {
            $tz = Get-TimeZone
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
            $before = [DateTime]::UtcNow; $sw = [Diagnostics.Stopwatch]::StartNew()
            for ($i = 0; $i -lt 2 -and -not $synced; $i++) {
                $null = w32tm /resync /rediscover 2>&1
                $synced = ($LASTEXITCODE -eq 0)
                if (-not $synced) { Start-Sleep -Seconds 3 }
            }
            $off = [math]::Round((([DateTime]::UtcNow - $before) - $sw.Elapsed).TotalMinutes)
            if ($off) { Write-Log "  the clock was $([math]::Abs($off)) minute(s) $(if ($off -lt 0) { 'fast' } else { 'slow' }) - corrected. If it happens again, replace the CR2032 battery." }
            if ($synced) { Write-Log "  clock synced: $(Get-Date -Format 'yyyy-MM-dd HH:mm')" }
            else { Write-Log "  could not sync the clock (no internet?). PC time is $(Get-Date -Format 'yyyy-MM-dd HH:mm') - check it." WARN }
        }
    }

    # ------------------------------------------------------------------ read-only checks
    Invoke-Step 'Record hardware inventory' {
        $cs   = Get-CimInstance Win32_ComputerSystem
        $cpu  = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        $ram  = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        $drv  = $env:SystemDrive.Substring(0, 1)
        $free = [math]::Round((New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace / 1GB, 1)
        $disk = $null; $diskModel = 'Unknown'; $type = 'Unknown'
        try {
            $num  = (Get-Partition -DriveLetter $drv -ErrorAction Stop | Select-Object -First 1).DiskNumber
            $disk = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq "$num" } | Select-Object -First 1
            if ($disk) { $diskModel = $disk.FriendlyName }
        } catch { }
        if (-not $disk) {      # storage cmdlets broken: the older class still gives model and size
            try {
                $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop |
                        Get-CimAssociatedInstance -ResultClassName Win32_DiskPartition -ErrorAction Stop | Select-Object -First 1 |
                        Get-CimAssociatedInstance -ResultClassName Win32_DiskDrive -ErrorAction Stop | Select-Object -First 1
                if ($disk) { $diskModel = $disk.Model }
            } catch { }
        } else {
            $type = "$($disk.MediaType)"
            # Old disks often report "Unspecified": a spinning disk has a spindle speed.
            if ($type -eq 'Unspecified' -and $disk.SpindleSpeed -gt 0 -and $disk.SpindleSpeed -lt [uint32]::MaxValue) { $type = 'HDD' }
        }
        $lastUpdate = ''; $updateAge = $null
        try {
            $hf = Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
            if ($hf) { $lastUpdate = $hf.InstalledOn.ToString('yyyy-MM-dd'); $updateAge = ((Get-Date) - $hf.InstalledOn).Days }
        } catch { }
        $supportEnd = Get-SupportEnd $win.Build $win.EditionID
        $row = [pscustomobject][ordered]@{
            Computer       = $env:COMPUTERNAME
            PcId           = Get-PcId
            Model          = ("$($cs.Manufacturer) $($cs.Model)").Trim()
            Windows        = $win.Name
            Edition        = $win.EditionID
            Version        = $win.Version
            Build          = $win.Patch
            SecurityUpdatesUntil = if ($supportEnd) { $supportEnd.ToString('yyyy-MM-dd') } else { '' }
            CPU            = "$cpu".Trim()
            RAM_GB         = $ram
            DiskType       = $type
            DiskModel      = $diskModel
            DiskSizeGB     = if ($disk) { [math]::Round($disk.Size / 1GB) } else { '' }
            FreeGB_C       = $free
            LastUpdate     = $lastUpdate
            TimeZoneBefore = $script:State.TimeZone
            CheckedOn      = (Get-Date).ToString('yyyy-MM-dd HH:mm')
            MachineSid     = Get-MachineSid
        }
        $row | Export-Csv -Path $inventoryFile -NoTypeInformation -Encoding UTF8
        Write-Log "  $($row.Model) | RAM $ram GB | disk $type $($row.DiskModel) | C: free $($row.FreeGB_C) GB | last update $lastUpdate"
        if ($ram -lt 4)           { Write-Log '  Less than 4 GB RAM: upgrade RAM on this PC first.' WARN }
        if ($free -lt 20)         { Write-Log '  Less than 20 GB free on C: - Windows updates may fail.' WARN }
        if ($supportEnd -and (Get-Date).Date -gt $supportEnd) {
            Write-Log "  Windows 11 $($win.Version) gets NO security updates since $($supportEnd.ToString('yyyy-MM-dd')). Upgrade it: Settings > Windows Update." WARN
        }
        if ($updateAge -gt 60)    { Write-Log "  Last Windows update was $updateAge days ago ($lastUpdate). Open Settings > Windows Update and install everything." WARN }
    }

    Invoke-Step 'Check security and update health' {
        try {
            $mp = Get-MpComputerStatus -ErrorAction Stop
            if ($mp.AMRunningMode -and $mp.AMRunningMode -ne 'Normal') { Write-Log "  Defender is in '$($mp.AMRunningMode)' - another antivirus is protecting this PC" }
            elseif (-not $mp.RealTimeProtectionEnabled) { Write-Log '  Defender real-time protection is OFF - turn it on in Windows Security' WARN }
            else { Write-Log '  Defender: on' }
            if ($mp.AMRunningMode -eq 'Normal' -and $mp.AntivirusSignatureAge -gt 14) { Write-Log "  Defender virus definitions are $($mp.AntivirusSignatureAge) days old - open Windows Security and update" WARN }
        } catch {
            $av = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue | ForEach-Object { $_.displayName })
            if ($av) { Write-Log "  Antivirus: $($av -join ', ')" } else { Write-Log '  No antivirus found!' WARN }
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
            if ((Test-FirewallRuleOn $rule) -eq $false) { Write-Log "  Firewall rule $rule is off - PCs cannot share updates on the LAN" WARN }
        }
        $paused = [datetime]::MinValue
        $pause  = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' -ErrorAction SilentlyContinue).PauseUpdatesExpiryTime
        if ($pause -and [datetime]::TryParse($pause, [ref]$paused) -and $paused -gt (Get-Date)) {
            Write-Log "  Windows Update is PAUSED until $($paused.ToString('yyyy-MM-dd')) - press 'Resume updates' in Settings > Windows Update" WARN
        }
        $remote = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue |
                    Where-Object { $_.PSChildName -match '^(AnyDesk|TeamViewer|RustDesk|UltraViewer|uvnc_service|tvnserver)' } | ForEach-Object { $_.PSChildName })
        if ($remote) { Write-Log "  Remote control software installed: $($remote -join ', '). Keep it only if YOU use it: update it and set a strong password. Otherwise uninstall it." WARN }
        $missing = @(Get-MissingWmi)
        if ($missing) {
            Write-Log "  Windows management (WMI) is damaged: $($missing -join ', ') missing. The kit works around it, but repair it. In an administrator window run: DISM /Online /Cleanup-Image /RestoreHealth   then: sfc /scannow   then: winmgmt /salvagerepository   then restart." WARN
        }
    }

    Invoke-Step 'Windows Firewall on for every network type' {
        foreach ($fw in @(Get-FirewallState)) {
            if ($fw.On) { continue }
            if (-not $Config.TurnOnFirewall) { Write-Log "  Firewall '$($fw.Name)' is OFF" WARN; continue }
            Backup-RegValue 'HKLM' 'HKLM:' "SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\$($fw.Key)" 'EnableFirewall'
            $null = netsh advfirewall set "$($fw.Name.ToLower())profile" state on 2>&1
            Write-Log "  Firewall '$($fw.Name)' was OFF - turned on. If a classroom program stops working, allow it in Windows Security > Firewall." WARN
        }
        $off = @(Get-FirewallState | Where-Object { -not $_.On })
        if ($off -and $Config.TurnOnFirewall) { throw "still off: $(($off | ForEach-Object { $_.Name }) -join ', ') (set by a policy or another security program?)" }
        if (-not $off) { Write-Log '  on: Domain, Private, Public' }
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
        Invoke-Step 'Website blocking in Edge + Chrome + Firefox' {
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
            # Firefox uses its own policy names (https://mozilla.github.io/policy-templates/).
            $ff = 'SOFTWARE\Policies\Mozilla\Firefox'
            Set-PolicyList "$ff\WebsiteFilter\Block"      @($sites        | ForEach-Object { ConvertTo-FirefoxPattern $_ })
            Set-PolicyList "$ff\WebsiteFilter\Exceptions" @($AllowedSites | ForEach-Object { ConvertTo-FirefoxPattern $_ })
            Set-Policy $ff 'DisablePrivateBrowsing' 1
            if ($Config.FamilyDns) {
                Set-Policy "$ff\DNSOverHTTPS" 'Enabled' 1
                Set-Policy "$ff\DNSOverHTTPS" 'ProviderURL' $Config.FamilyDns 'String'
                Set-Policy "$ff\DNSOverHTTPS" 'Locked' 1
                Set-Policy "$ff\DNSOverHTTPS" 'Fallback' 0      # never fall back to unfiltered DNS
            }
            # Blocks NEW add-ons only. (ExtensionSettings "blocked" would delete installed ones: no undo.)
            if ($Config.BlockExtensions) { Set-Policy "$ff\InstallAddonsPermission" 'Default' 0 }
            $adult = if ($Config.FamilyDns) { '18+ sites blocked by family DNS' } else { '18+ filter OFF' }
            Write-Log "  $($sites.Count) sites blocked; $adult; private windows off; SafeSearch forced (Edge, Chrome)"
            Write-Log '  Takes effect when the browser is reopened. Check on the PC: edge://policy, chrome://policy, about:policies (Firefox)'
        }

        Invoke-Step 'Look for other browsers and game apps (read-only)' {
            $found = @()
            $machine = @("$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe", "$env:ProgramFiles\Opera\opera.exe")
            $perUser = @('AppData\Local\Programs\Opera\opera.exe',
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
            foreach ($f in $found) { Write-Log "  found: $f - NOT controlled by the website blocking. Uninstall it (Settings > Apps > Installed apps)." WARN }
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
        $t = Get-DefragTask
        if (-not $t.Enabled) {
            $script:State.DefragWasOff = $true; Save-Backup
            $t.Enabled = $true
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
            $mode = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' -ErrorAction SilentlyContinue).DODownloadMode
            if ($mode -eq 1) { Write-Log '  Delivery Optimization: LAN mode is set (live status not readable on this PC)' }
            else             { Write-Log '  Delivery Optimization: LAN mode is NOT set' WARN }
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
            else { Write-Log "  CANNOT reach $dohHost - Edge, Chrome and Firefox will not open websites! Check the internet. If your network blocks it: set FamilyDns = '' then run UNDO and OPTIMIZE again." WARN }
        }
    }
}
finally {
    try { Save-Backup } catch { Write-Log "Could not save backup: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

# ---- Copy results to the USB stick / shared folder
if ($kitOk) {
    $label           = Get-PcLabel
    $copiedBackup    = Copy-ToKit $BackupFile "$($label)_backup.json"
    $copiedInventory = Copy-ToKit $inventoryFile
    $copied = $copiedBackup -and $copiedInventory
    if ($copiedBackup)    { Remove-OldNameFiles '' '_backup.json' }
    if ($copiedInventory) { Remove-OldNameFiles 'inventory_' '.csv' }
    # Rebuild the combined inventory from every PC's own file (safe when several PCs run at once).
    # Files from older kit versions have no PcId: cloned PCs overwrote each other there, so they are skipped.
    $all = @(Get-ChildItem -Path $KitLogDir -Filter 'inventory_*.csv' -ErrorAction SilentlyContinue |
             ForEach-Object { try { Import-Csv -LiteralPath $_.FullName } catch { } } | Where-Object { $_.Computer -and $_.PSObject.Properties['PcId'] })
    try {
        if ($all.Count) { $all | Sort-Object Computer, PcId | Select-Object $inventoryColumns | Export-Csv (Join-Path $KitLogDir 'inventory.csv') -NoTypeInformation -Encoding UTF8 -ErrorAction Stop }
    } catch { Write-Log 'Could not update logs\inventory.csv (is it open in Excel?). It is rebuilt on the next run.' WARN }
    foreach ($m in @(Get-CloneWarnings $all (Get-PcId) $env:COMPUTERNAME (Get-MachineSid))) { Write-Log $m WARN }
    if (-not $copied) { Write-Log "Could not copy results to $KitLogDir. They are on this PC in $StateDir." WARN }
}

if ($script:Failures -eq 0) { Write-Log "=== Finished: no errors, $($script:Warnings) warning(s). RESTART this PC to apply everything. ===" OK }
else { Write-Log "=== Finished with $($script:Failures) error(s) and $($script:Warnings) warning(s) - read the red lines. RESTART this PC. ===" ERROR }
Write-Log "Log on this PC: $script:LogFile"
if ($kitOk -and -not (Copy-ToKit $script:LogFile)) { Write-Host "Could not copy the log to $KitLogDir" -ForegroundColor Yellow }
if ($script:Failures -gt 0) { exit 1 }
exit 0
