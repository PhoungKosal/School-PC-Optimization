<#
  School PC Optimization: safe, reversible tuning for Windows 11 lab PCs.
  Start it with 1-OPTIMIZE.bat. Undo everything with 2-UNDO.bat.
  Safe to run more than once.
#>

# ================= SETTINGS: change these to fit your school =================
$Config = @{
    SchoolStartHour        = 7       # Windows will NOT restart for updates between these hours
    SchoolEndHour          = 17      # (24-hour clock, at most 18 hours apart)
    DeferFeatureUpdateDays = 180     # delay the big yearly Windows upgrade. Security updates still install.
    DisableOneDrive        = $true   # set $true only if your school does NOT use OneDrive
    DisableWidgets         = $true   # Widgets/News panel uses a lot of RAM
    BlockBackgroundApps    = $true   # Store apps cannot run in the background
    DisableTelemetry       = $true   # turn off the DiagTrack data-collection service
    CleanTempOlderThanDays = 7
}
# =============================================================================

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
Initialize-Log 'optimize'
Read-Backup
Write-Log "=== Optimizing $env:COMPUTERNAME ==="

$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -match 'Home') {
    Write-Log 'This PC runs Windows 11 HOME. Windows ignores the Update and Widgets settings on Home. Other steps still work.' WARN
}

try {
    Invoke-Step 'Record hardware inventory' {
        $cs   = Get-CimInstance Win32_ComputerSystem
        $cpu  = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
        $ram  = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        $drv  = $env:SystemDrive.Substring(0, 1)
        $vol  = Get-Volume -DriveLetter $drv
        $disk = $null
        try {
            $num  = (Get-Partition -DriveLetter $drv | Select-Object -First 1).DiskNumber
            $disk = Get-PhysicalDisk | Where-Object { $_.DeviceId -eq "$num" } | Select-Object -First 1
        } catch { }
        $row = [pscustomobject][ordered]@{
            Computer  = $env:COMPUTERNAME
            Windows   = $os.Caption
            Build     = $os.BuildNumber
            CPU       = $cpu
            RAM_GB    = $ram
            DiskType  = if ($disk) { "$($disk.MediaType)" } else { 'Unknown' }
            DiskModel = if ($disk) { $disk.FriendlyName } else { 'Unknown' }
            FreeGB_C  = [math]::Round($vol.SizeRemaining / 1GB, 1)
            Date      = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        }
        $csv  = Join-Path $script:LogDir 'inventory.csv'
        $rows = @()
        if (Test-Path $csv) { $rows = @(Import-Csv $csv | Where-Object { $_.Computer -ne $env:COMPUTERNAME }) }
        $rows += $row
        $rows | Sort-Object Computer | Export-Csv $csv -NoTypeInformation -Encoding UTF8
        Write-Log "  RAM $ram GB | disk $($row.DiskType) $($row.DiskModel) | C: free $($row.FreeGB_C) GB"
        if ($ram -lt 4)          { Write-Log '  Less than 4 GB RAM: this PC should get a RAM upgrade first.' WARN }
        if ($row.FreeGB_C -lt 20) { Write-Log '  Less than 20 GB free on C: - updates may fail.' WARN }
    }

    Invoke-Step 'Windows Update: no restarts during school hours' {
        $wu    = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $hours = ($Config.SchoolEndHour - $Config.SchoolStartHour + 24) % 24
        if ($hours -eq 0 -or $hours -gt 18) { throw 'SchoolStartHour/SchoolEndHour must be 1 to 18 hours apart.' }
        Set-Policy $wu 'SetActiveHours'   1
        Set-Policy $wu 'ActiveHoursStart' $Config.SchoolStartHour
        Set-Policy $wu 'ActiveHoursEnd'   $Config.SchoolEndHour
        Set-Policy $wu 'DeferFeatureUpdates' 1
        Set-Policy $wu 'DeferFeatureUpdatesPeriodInDays' $Config.DeferFeatureUpdateDays
        Write-Log "  no update restarts $($Config.SchoolStartHour):00-$($Config.SchoolEndHour):00; big upgrades delayed $($Config.DeferFeatureUpdateDays) days"
    }

    Invoke-Step 'Delivery Optimization: share updates between lab PCs only (LAN)' {
        Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 1
    }

    Invoke-Step 'Power plan: High Performance' {
        $guidRx = '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'
        $cur = [regex]::Match((powercfg /getactivescheme | Out-String), $guidRx).Value
        if (-not $script:State.PowerScheme -and $cur) { $script:State.PowerScheme = $cur }
        $hp = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
        $null = powercfg /setactive $hp 2>$null
        if ($LASTEXITCODE -ne 0) {   # plan is hidden on some PCs: create it
            $new = [regex]::Match((powercfg -duplicatescheme $hp | Out-String), $guidRx).Value
            if (-not $new) { throw 'High Performance plan not available on this PC.' }
            $null = powercfg /setactive $new
        }
    }

    Invoke-Step 'Turn off Game Bar / game recording' {
        Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
    }

    Invoke-Step 'Edge: stop running in the background when closed' {
        Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'StartupBoostEnabled'  0
        Set-Policy 'SOFTWARE\Policies\Microsoft\Edge' 'BackgroundModeEnabled' 0
    }

    if ($Config.DisableWidgets) {
        Invoke-Step 'Turn off Widgets / News panel' {
            Set-Policy 'SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
        }
    }

    if ($Config.BlockBackgroundApps) {
        Invoke-Step 'Stop Store apps running in the background' {
            Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2
        }
    }

    if ($Config.DisableOneDrive) {
        Invoke-Step 'Turn off OneDrive' {
            Set-Policy 'SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 1
        }
    }

    Invoke-Step 'Services: only 2 safe changes' {
        if ($Config.DisableTelemetry) {
            Set-ServiceStart 'DiagTrack' 4          # telemetry -> Disabled
            Stop-Service DiagTrack -Force -ErrorAction SilentlyContinue
        }
        Set-ServiceStart 'MapsBroker' 3             # offline maps -> Manual (starts only if needed)
    }

    Invoke-Step 'Visual effects: best performance (all profiles + new accounts)' {
        $hives = Mount-UserHives
        try {
            foreach ($h in $hives) {
                $s = "USER:$($h.Id)"
                $u = @{ Scope = $s; Root = $h.Root }
                Set-RegValue @u -Key 'Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' -Name 'VisualFXSetting' -Value 3
                Set-RegValue @u -Key 'Control Panel\Desktop' -Name 'UserPreferencesMask' -Type 'Binary' `
                             -Value ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00))
                Set-RegValue @u -Key 'Control Panel\Desktop\WindowMetrics' -Name 'MinAnimate' -Value '0' -Type 'String'
                Set-RegValue @u -Key 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'TaskbarAnimations' -Value 0
                Set-RegValue @u -Key 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 0
                Write-Log "  applied to profile: $($h.Label)"
            }
        } finally { Dismount-UserHives $hives }
    }

    Invoke-Step 'Keep weekly disk optimization (defrag) turned on' {
        $t = Get-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction Stop
        if ($t.State -eq 'Disabled') { $null = Enable-ScheduledTask -InputObject $t; Write-Log '  was off - turned on' }
        else { Write-Log '  already on' }
    }

    Invoke-Step "Delete temp files older than $($Config.CleanTempOlderThanDays) days" {
        $cutoff  = (Get-Date).AddDays(-$Config.CleanTempOlderThanDays)
        $folders = @("$env:SystemRoot\Temp") + @(Get-UserProfiles | ForEach-Object { Join-Path $_.Path 'AppData\Local\Temp' })
        $freed = 0
        foreach ($f in $folders) {
            if (-not (Test-Path $f)) { continue }
            Get-ChildItem -Path $f -Recurse -Force -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt $cutoff } |
                ForEach-Object {
                    $len = $_.Length
                    try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $freed += $len } catch { }
                }
        }
        Write-Log ('  freed {0:N0} MB' -f ($freed / 1MB))
    }

    Invoke-Step 'List startup programs (review these yourself)' {
        Get-CimInstance Win32_StartupCommand | Sort-Object Name | ForEach-Object {
            Write-Log ('  {0}  [{1}]  {2}' -f $_.Name, $_.User, $_.Command)
        }
        Write-Log '  To turn one off: Task Manager > Startup apps. Nothing was changed here.'
    }
}
finally {
    Save-Backup
}

if ($script:Failures -eq 0) { Write-Log "=== Finished with no errors. RESTART this PC to apply everything. ===" OK }
else { Write-Log "=== Finished with $($script:Failures) error(s) - see log above. Restart this PC. ===" WARN }
Write-Log "Log: $script:LogFile"
