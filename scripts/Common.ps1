# Shared helpers for Optimize.ps1, Restore.ps1 and the tests.
# Windows PowerShell 5.1 compatible. Keep this file ASCII-only (5.1 reads BOM-less files as ANSI).

$KitRoot    = Split-Path $PSScriptRoot -Parent
$KitLogDir  = Join-Path $KitRoot 'logs'
$StateDir   = Join-Path $env:ProgramData 'SchoolPCOptimize'
$BackupFile = Join-Path $StateDir 'backup.json'
$script:Failures = 0
$script:Warnings = 0

function Test-IsAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    if (-not (Test-IsAdmin)) {
        Write-Host 'Please run this as Administrator (double-click the .bat file).' -ForegroundColor Red
        exit 1
    }
}

# Windows edition: EditionID is not translated, unlike the "Caption" text.
function Get-WindowsInfo {
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    [pscustomobject]@{
        EditionID = $cv.EditionID
        IsHome    = ($cv.EditionID -like 'Core*')       # Core, CoreSingleLanguage, CoreCountrySpecific
        Build     = [int]$cv.CurrentBuild
        Version   = $cv.DisplayVersion
        Name      = (Get-CimInstance Win32_OperatingSystem).Caption
    }
}

# ---------------------------------------------------------------- logging
# The log is written on the PC first (safe if the USB stick is pulled out),
# then copied to the kit's logs folder at the end.

function Initialize-Log([string]$Kind, [string]$Prefix = $env:COMPUTERNAME) {
    $dir = Join-Path $StateDir 'logs'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $script:LogFile = Join-Path $dir ('{0}_{1}_{2:yyyyMMdd-HHmmss}.txt' -f $Prefix, $Kind, (Get-Date))
}

function Write-Log([string]$Msg, [string]$Level = 'INFO') {
    if ($Level -eq 'WARN') { $script:Warnings++ }
    $line  = '{0:HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Msg
    $color = @{ INFO = 'Gray'; OK = 'Green'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    if (-not $color) { $color = 'Gray' }
    Write-Host $line -ForegroundColor $color
    if ($script:LogFile) {
        try { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch { }
    }
}

# Runs one step. A failure is logged and the next step still runs.
function Invoke-Step([string]$Name, [scriptblock]$Action) {
    Write-Log "--- $Name"
    try {
        & $Action
        Write-Log "$($Name): done" OK
    } catch {
        Write-Log "$($Name): FAILED - $($_.Exception.Message)" ERROR
        $script:Failures++
    }
}

function Test-KitWritable {
    try {
        New-Item -ItemType Directory -Force -Path $KitLogDir -ErrorAction Stop | Out-Null
        $probe = Join-Path $KitLogDir ".write-test-$env:COMPUTERNAME"
        Set-Content -Path $probe -Value 'x' -ErrorAction Stop
        Remove-Item $probe -Force -ErrorAction SilentlyContinue
        $true
    } catch { $false }
}

# Copies one file into the kit's logs folder. Returns $true on success.
function Copy-ToKit([string]$Path, [string]$Name) {
    if (-not $Path -or -not (Test-Path $Path)) { return $false }
    if (-not $Name) { $Name = Split-Path $Path -Leaf }
    try {
        New-Item -ItemType Directory -Force -Path $KitLogDir -ErrorAction Stop | Out-Null
        Copy-Item -Path $Path -Destination (Join-Path $KitLogDir $Name) -Force -ErrorAction Stop
        $true
    } catch { $false }
}

# ---------------------------------------------------------------- PC identity
# Lab PCs are often cloned from one image and then all have the SAME name (seen in the field:
# several PCs all called DESKTOP-xxxx). The PC name alone is not enough to tell their files
# apart on the USB stick, so we add an ID of the hardware: the BIOS serial number (on Dell
# PCs this is the service tag), else the motherboard UUID, else the Windows MachineGuid.

function Get-HardwareId {
    $junk = '^(|0+|none|default string|to be filled by o\.e\.m\.|system serial number|not specified|not applicable|n/a|chassis serial number)$'
    $id = ''
    try { $id = "$((Get-CimInstance Win32_BIOS -ErrorAction Stop).SerialNumber)".Trim() } catch { }
    if ($id -match $junk) {
        $id = ''
        try {
            $u = "$((Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop).UUID)".Trim()
            if ($u -and $u -notmatch '^[0F-]+$') { $id = $u }
        } catch { }
    }
    if (-not $id) { $id = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Cryptography' -ErrorAction SilentlyContinue).MachineGuid)" }
    $id = $id -replace '[^A-Za-z0-9-]', ''
    if ($id.Length -gt 40) { $id = $id.Substring(0, 40) }
    if (-not $id) { $id = 'unknown' }
    $id
}

# File name prefix on the USB stick: PCNAME_HARDWAREID
function Get-KitPrefix([string]$HardwareId) { '{0}_{1}' -f $env:COMPUTERNAME, $HardwareId }

# ---------------------------------------------------------------- WMI fallbacks
# On some PCs parts of WMI are damaged: Get-Volume / Get-PhysicalDisk / Get-ScheduledTask then
# fail with "Invalid namespace" (seen in the field). The functions below fall back to methods
# that do not use those WMI namespaces.

# Returns $true if the WMI namespace + class can be read.
function Test-WmiClass([string]$Namespace, [string]$Class) {
    try { $null = Get-CimClass -Namespace $Namespace -ClassName $Class -ErrorAction Stop; $true } catch { $false }
}

# Disk of the Windows drive: Type (SSD/HDD/Unknown), Model, SizeGB, FreeGB ($null = unknown).
function Get-SystemDiskInfo([switch]$NoStorageWmi) {
    $drv  = $env:SystemDrive.Substring(0, 1)
    $info = [pscustomobject]@{ Type = 'Unknown'; Model = 'Unknown'; SizeGB = $null; FreeGB = $null; Source = '' }
    if (-not $NoStorageWmi) {
        try {
            $num  = (Get-Partition -DriveLetter $drv -ErrorAction Stop | Select-Object -First 1).DiskNumber
            $disk = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq "$num" } | Select-Object -First 1
            if ($disk) {
                $type = "$($disk.MediaType)"
                # Old disks often report "Unspecified": a spinning disk has a spindle speed.
                if ($type -eq 'Unspecified' -and $disk.SpindleSpeed -gt 0 -and $disk.SpindleSpeed -lt [uint32]::MaxValue) { $type = 'HDD' }
                if ($type -and $type -ne 'Unspecified') { $info.Type = $type }
                if ($disk.FriendlyName) { $info.Model = "$($disk.FriendlyName)".Trim() }
                if ($disk.Size) { $info.SizeGB = [math]::Round($disk.Size / 1GB) }
                $info.Source = 'storage'
            }
        } catch { }
    }
    if ($info.Model -eq 'Unknown') {
        # Classic WMI (root\cimv2) path: C: -> partition -> physical disk.
        try {
            $part = Get-CimInstance -Query "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='$($drv):'} WHERE AssocClass=Win32_LogicalDiskToPartition" -ErrorAction Stop | Select-Object -First 1
            if ($part) {
                $d = Get-CimInstance -Query "ASSOCIATORS OF {Win32_DiskPartition.DeviceID='$($part.DeviceID)'} WHERE AssocClass=Win32_DiskDriveToDiskPartition" -ErrorAction Stop | Select-Object -First 1
                if ($d) {
                    $info.Model  = "$($d.Model)".Trim()
                    $info.SizeGB = [math]::Round($d.Size / 1GB)
                    if ($info.Model -match 'SSD|NVMe|Solid State') { $info.Type = 'SSD' }
                    $info.Source = 'cimv2'
                }
            }
        } catch { }
    }
    # Free space straight from the file system: no WMI at all.
    try { $info.FreeGB = [math]::Round(([IO.DriveInfo]"$($drv)").TotalFreeSpace / 1GB, 1) } catch { }
    $info
}

# The weekly "Optimize drives" task, through the Task Scheduler COM API (no WMI).
function Get-DefragTask {
    $svc = New-Object -ComObject Schedule.Service
    $svc.Connect()
    $svc.GetFolder('\Microsoft\Windows\Defrag').GetTask('ScheduledDefrag')
}

# ---------------------------------------------------------------- Windows support
# Last day of security updates for each Windows 11 version (Microsoft lifecycle).
# Home/Pro get 24 months, Enterprise/Education 36 months. LTSC/IoT editions: not listed.
function Get-WindowsSupportEnd([string]$Version, [string]$EditionID) {
    $long = @{ '21H2' = '2024-10-08'; '22H2' = '2025-10-14'; '23H2' = '2026-11-10'; '24H2' = '2027-10-12'; '25H2' = '2028-10-10' }
    $std  = @{ '21H2' = '2023-10-10'; '22H2' = '2024-10-08'; '23H2' = '2025-11-11'; '24H2' = '2026-10-13'; '25H2' = '2027-10-12' }
    if ($EditionID -match 'LTSC|EnterpriseS|IoT|Server') { return $null }
    $table = if ($EditionID -match '^(Enterprise|Education)') { $long } else { $std }
    if (-not $Version -or -not $table.ContainsKey($Version)) { return $null }
    [datetime]::ParseExact($table[$Version], 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

# ---------------------------------------------------------------- Firefox
# Firefox does not read the Edge/Chrome block list. Its own WebsiteFilter policy uses match
# patterns: 'youtube.com' -> '*://*.youtube.com/*' (also matches youtube.com itself),
# 'mozilla.org/firefox' -> '*://*.mozilla.org/firefox*'.
function ConvertTo-FirefoxPattern([string]$Site) {
    $s = "$Site".Trim().ToLower()
    if (-not $s) { return $null }
    $i = $s.IndexOf('/')
    if ($i -lt 0) { return "*://*.$s/*" }
    $host_ = $s.Substring(0, $i); $path = $s.Substring($i).TrimEnd('*')
    "*://*.$host_$path*"
}

# ---------------------------------------------------------------- inventory
$InventoryColumns = 'Computer', 'HardwareId', 'Model', 'Windows', 'Edition', 'Version', 'Build', 'SupportEnds', 'CPU', 'RAM_GB',
                    'DiskType', 'DiskModel', 'DiskSizeGB', 'FreeGB_C', 'LastUpdate', 'TimeZoneBefore', 'CheckedOn',
                    'NewName', 'AnyDeskId', 'AdminAccounts'

# Combines every PC's inventory file into one list. Files from older kit versions (no HardwareId
# column) are only used for PC names that have no newer row, so a re-run PC is not listed twice.
# A renamed PC leaves files under its old and new name: only its newest row is kept.
function Merge-Inventory([string[]]$Files) {
    $new = @(); $old = @()
    foreach ($f in $Files) {
        $fileRows = @()
        try { $fileRows = @(Import-Csv -Path $f -ErrorAction Stop) } catch { continue }   # being written by another PC
        foreach ($r in $fileRows) {
            if ($r.PSObject.Properties['HardwareId']) { $new += $r } else { $old += $r }
        }
    }
    $latest = @($new | Group-Object HardwareId | ForEach-Object {
        if ($_.Name) { $_.Group | Sort-Object CheckedOn -Descending | Select-Object -First 1 } else { $_.Group }
    })
    $names = @($latest | ForEach-Object { $_.Computer })
    $rows  = @($latest) + @($old | Where-Object { $names -notcontains $_.Computer })
    @($rows | Select-Object -Property $InventoryColumns | Sort-Object Computer, HardwareId)
}

# Other PCs (different hardware) in the inventory that use the same PC name as this one.
function Find-SameNamePCs($Rows, [string]$Computer, [string]$HardwareId) {
    @($Rows | Where-Object { $_.Computer -eq $Computer -and $_.HardwareId -and $_.HardwareId -ne $HardwareId } |
          ForEach-Object { $_.HardwareId } | Select-Object -Unique)
}

# Other PCs (different hardware) with the same AnyDesk ID: a cloned AnyDesk installation.
function Find-SameAnyDeskId($Rows, [string]$AnyDeskId, [string]$HardwareId) {
    if (-not $AnyDeskId) { return @() }
    @($Rows | Where-Object { $_.AnyDeskId -eq $AnyDeskId -and $_.HardwareId -and $_.HardwareId -ne $HardwareId } |
          ForEach-Object { "$($_.Computer) ($($_.HardwareId))" } | Select-Object -Unique)
}

# ---------------------------------------------------------------- PC names
# pc-names.csv in the kit folder: Serial,NewName - one line per PC.

# A valid Windows PC name: 1-15 letters, digits or '-', not only digits, no '-' at the start or end.
function Test-PcName([string]$Name) {
    $Name -match '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,13}[A-Za-z0-9])?$' -and $Name -notmatch '^\d+$'
}

# Same clean-up as Get-HardwareId, so serials typed by hand still match.
function ConvertTo-SerialKey([string]$Serial) { ("$Serial" -replace '[^A-Za-z0-9-]', '').ToUpper() }

# Reads and checks the list. Returns Map (serial -> name), Errors (texts) and Exists.
function Read-PcNameList([string]$Path) {
    $r = [pscustomobject]@{ Map = @{}; Errors = @(); Exists = (Test-Path -LiteralPath $Path) }
    if (-not $r.Exists) { return $r }
    try { $rows = @(Import-Csv -LiteralPath $Path -ErrorAction Stop) } catch { $r.Errors += "cannot read it: $($_.Exception.Message)"; return $r }
    if ($rows.Count -and -not ($rows[0].PSObject.Properties['Serial'] -and $rows[0].PSObject.Properties['NewName'])) {
        $r.Errors += 'the first line must be: Serial,NewName'; return $r
    }
    $seenNames = @{}
    $line = 1
    foreach ($row in $rows) {
        $line++
        $serial = ConvertTo-SerialKey $row.Serial
        $name   = "$($row.NewName)".Trim()
        if (-not $serial -and -not $name) { continue }                        # empty line
        if (-not $serial)              { $r.Errors += "line $($line): serial is missing"; continue }
        if (-not (Test-PcName $name))  { $r.Errors += "line $($line): '$name' is not a valid PC name (1-15 letters, digits or -, not only digits)"; continue }
        if ($r.Map.ContainsKey($serial)) { $r.Errors += "line $($line): serial $serial is listed twice"; continue }
        if ($seenNames.ContainsKey($name.ToUpper())) { $r.Errors += "line $($line): name $name is used twice"; continue }
        $r.Map[$serial] = $name
        $seenNames[$name.ToUpper()] = $true
    }
    $r
}

# The name Windows will use after the next restart (differs from $env:COMPUTERNAME after a rename).
function Get-PendingComputerName {
    "$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName)"
}

# What Undo must do with the PC name:
#   'none'    nothing was renamed, or the original name is already back
#   'rename'  put the original name back
#   'changed' someone renamed the PC again after us: leave it alone
function Get-RenameBackAction([string]$Original, [string]$RenamedTo, [string]$Pending) {
    if (-not $Original -or -not $RenamedTo) { return 'none' }
    if ($Pending -eq $Original) { return 'none' }
    if ($Pending -ne $RenamedTo) { return 'changed' }
    'rename'
}

# Renames this PC (takes effect after restart). Falls back to the registry when the new name is
# the same as the running name (Rename-Computer refuses that, e.g. Undo before a restart).
function Set-PcName([string]$Name) {
    if ($Name -eq $env:COMPUTERNAME) {
        Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -Name 'ComputerName' -Value $Name -ErrorAction Stop
        Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -Name 'NV Hostname' -Value $Name -ErrorAction Stop
    } else {
        Rename-Computer -NewName $Name -Force -WarningAction SilentlyContinue -ErrorAction Stop
    }
    if ((Get-PendingComputerName) -ne $Name) { throw "the PC name is still '$(Get-PendingComputerName)'" }
}

# Asks for a line of text, but gives up after $Seconds so an unattended run never hangs.
# Returns $null on timeout or when there is no keyboard (e.g. started by a scheduled task).
function Read-LineWithTimeout([string]$Prompt, [int]$Seconds) {
    try { if ([Console]::IsInputRedirected -or $Host.Name -ne 'ConsoleHost') { return $null } } catch { return $null }
    Write-Host $Prompt -ForegroundColor Cyan -NoNewline
    $text = ''; $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 100; continue }
        $k = [Console]::ReadKey($true)
        $deadline = (Get-Date).AddSeconds($Seconds)          # typing keeps the prompt open
        if ($k.Key -eq 'Enter') { Write-Host ''; return $text }
        if ($k.Key -eq 'Backspace') { if ($text.Length) { $text = $text.Substring(0, $text.Length - 1); Write-Host "`b `b" -NoNewline }; continue }
        if ($k.KeyChar -and -not [char]::IsControl($k.KeyChar)) { $text += $k.KeyChar; Write-Host $k.KeyChar -NoNewline }
    }
    Write-Host ''
    $null
}

# ---------------------------------------------------------------- Windows version
# Windows 11 versions look like '23H2'. Returns -1, 0 or 1 (or $null if one is not in that form).
function Compare-WindowsVersion([string]$A, [string]$B) {
    if ($A -notmatch '^\d\dH[12]$' -or $B -notmatch '^\d\dH[12]$') { return $null }
    [math]::Sign([string]::CompareOrdinal($A.ToUpper(), $B.ToUpper()))
}

# ---------------------------------------------------------------- remote access + accounts

# AnyDesk: installed? starts with Windows? its ID (from C:\ProgramData\AnyDesk\system.conf).
function Get-AnyDeskInfo([string]$ConfDir = (Join-Path $env:ProgramData 'AnyDesk')) {
    $i = [pscustomobject]@{ Installed = $false; AutoStart = @(); Id = '' }
    $exe = @("${env:ProgramFiles(x86)}\AnyDesk\AnyDesk.exe", "$env:ProgramFiles\AnyDesk\AnyDesk.exe") | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    $svc = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\AnyDesk' -ErrorAction SilentlyContinue
    if ($exe -or $svc) { $i.Installed = $true }
    if ($svc -and $svc.Start -eq 2) { $i.AutoStart += 'Windows service (automatic)' }
    foreach ($run in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        $p = Get-ItemProperty $run -ErrorAction SilentlyContinue
        if ($p) { foreach ($n in $p.PSObject.Properties) { if ("$($n.Value)" -match 'anydesk') { $i.Installed = $true; $i.AutoStart += "startup entry '$($n.Name)'" } } }
    }
    $conf = Join-Path $ConfDir 'system.conf'
    if (Test-Path -LiteralPath $conf) {
        $m = Select-String -LiteralPath $conf -Pattern '^\s*ad\.anynet\.id\s*=\s*(\d+)' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m) { $i.Id = $m.Matches[0].Groups[1].Value }
    }
    $i
}

# Local user profiles (people who sign in on this PC) that are in the Administrators group.
# The built-in Administrator account (RID 500) is not counted. Returns account names.
function Get-AdminProfiles {
    $adminSids = @()
    try {
        $adminSids = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { "$($_.SID)" })
    } catch {
        # Get-LocalGroupMember fails when the group has a deleted account in it: read it through ADSI.
        $g = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
        foreach ($m in @(([ADSI]"WinNT://./$g,group").Invoke('Members'))) {
            $bytes = [byte[]]$m.GetType().InvokeMember('objectSid', 'GetProperty', $null, $m, $null)
            $adminSids += (New-Object Security.Principal.SecurityIdentifier $bytes, 0).Value
        }
    }
    @(Get-UserProfiles | Where-Object { $adminSids -contains $_.Id -and $_.Id -notmatch '-500$' } | ForEach-Object {
        try { (New-Object Security.Principal.SecurityIdentifier $_.Id).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1] }
        catch { Split-Path $_.Path -Leaf }
    })
}

# ---------------------------------------------------------------- WMI repository
# Result of 'winmgmt /verifyrepository' (read-only check). Exit code 0 = consistent.
function Test-WmiRepository {
    $out = (& "$env:SystemRoot\System32\wbem\winmgmt.exe" /verifyrepository 2>&1 | Out-String).Trim()
    [pscustomobject]@{ Consistent = ($LASTEXITCODE -eq 0); Code = $LASTEXITCODE; Text = $out }
}

# ---------------------------------------------------------------- firewall
# Private profile on/off as stored by Windows (1 = on, 0 = off, $null = not set = on).
function Get-PrivateFirewallState {
    $v = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\StandardProfile' -ErrorAction SilentlyContinue).EnableFirewall
    if ($null -eq $v) { return 1 }
    [int]$v
}

function Set-PrivateFirewallState([ValidateSet('on', 'off')][string]$State) {
    $null = & netsh.exe advfirewall set privateprofile state $State 2>&1
    if ($LASTEXITCODE -ne 0) { throw "netsh failed (code $LASTEXITCODE)" }
}

# ---------------------------------------------------------------- backup file
# backup.json keeps the ORIGINAL state of everything we change, so Undo can put it back.

# HardwareId is $null here on purpose: Read-Backup must show whether an OLD backup had one.
function New-State {
    @{  Version = 3; Computer = $env:COMPUTERNAME; HardwareId = $null; Created = (Get-Date).ToString('s')
        PowerScheme = $null; CreatedPowerScheme = $null; TimeZone = $null
        OriginalComputerName = $null; RenamedTo = $null; FirewallPrivateOriginal = $null
        Registry    = New-Object System.Collections.ArrayList
        CreatedKeys = New-Object System.Collections.ArrayList }
}

# Loads the backup. Throws if the file exists but is damaged: the caller must stop then,
# because continuing would record already-changed values as "original".
function Read-Backup([string]$Path = $BackupFile) {
    $s = New-State
    if (Test-Path $Path) {
        $j = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $j) { throw "Backup file is empty: $Path" }
        foreach ($r in @($j.Registry))    { if ($r) { [void]$s.Registry.Add($r) } }
        foreach ($k in @($j.CreatedKeys)) { if ($k) { [void]$s.CreatedKeys.Add($k) } }
        foreach ($n in 'Computer', 'HardwareId', 'Created', 'PowerScheme', 'CreatedPowerScheme', 'TimeZone',
                       'OriginalComputerName', 'RenamedTo', 'FirewallPrivateOriginal') {
            # "$null -ne" and not "if ($j.$n)": FirewallPrivateOriginal = 0 is a real value.
            if ($j.PSObject.Properties[$n] -and $null -ne $j.$n -and "$($j.$n)" -ne '') { $s[$n] = $j.$n }
        }
    }
    $script:State = $s
}

# Writes a temp file first, then swaps it in, so a power cut never leaves a half-written backup.
function Save-Backup {
    New-Item -ItemType Directory -Force -Path (Split-Path $BackupFile) | Out-Null
    $tmp  = "$BackupFile.tmp"
    $json = $script:State | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
    # [NullString]::Value: PowerShell would turn $null into "" here, which .NET rejects.
    if (Test-Path $BackupFile) { [IO.File]::Replace($tmp, $BackupFile, [NullString]::Value) }
    else                       { [IO.File]::Move($tmp, $BackupFile) }
}

# Can Undo use this backup on this PC? Yes if it was made on this hardware, or if the PC name
# matches the name at backup time, the name Optimize gave it, or its original name.
function Test-BackupBelongsHere($State, [string]$Name, [string]$HardwareId) {
    if ($State.HardwareId -and $State.HardwareId -eq $HardwareId) { return $true }
    if (-not $State.Computer) { return $true }
    @(@($State.Computer, $State.RenamedTo, $State.OriginalComputerName) | Where-Object { $_ }) -contains $Name
}

# ---------------------------------------------------------------- registry
# Scope says WHERE a value lives, independent of how the hive is mounted right now:
#   'HKLM'          machine settings
#   'HKCU'          current user (used by the tests only)
#   'USER:<sid>'    one user profile, 'USER:Default' = template for new accounts

function Find-BackupEntry([string]$Id) {
    foreach ($e in $script:State.Registry) { if ($e.Id -eq $Id) { return $e } }
    $null
}

# Saves the original state of one value (only the first time it is touched).
function Backup-RegValue([string]$Scope, [string]$Root, [string]$Key, [string]$Name) {
    $id = "$Scope|$Key|$Name"
    if (Find-BackupEntry $id) { return }
    $existed = $false; $old = $null; $kind = $null
    $path = "$Root\$Key"
    if (Test-Path $path) {
        $k = Get-Item -Path $path
        try {
            if ($k.GetValueNames() -contains $Name) {
                $existed = $true
                $old  = $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
                $kind = $k.GetValueKind($Name).ToString()
            }
        } finally { $k.Close() }
    }
    [void]$script:State.Registry.Add([pscustomobject]@{
        Id = $id; Scope = $Scope; Key = $Key; Name = $Name; Existed = $existed; Value = $old; Type = $kind })
    Save-Backup   # save BEFORE changing anything
}

function Set-RegValue {
    param([string]$Scope, [string]$Root, [string]$Key, [string]$Name, $Value, [string]$Type = 'DWord')
    Backup-RegValue $Scope $Root $Key $Name
    $path = "$Root\$Key"
    if (-not (Test-Path $path)) {
        # Remember every key we create, so Undo can remove them again if they end up empty.
        $k = $Key; $added = $false
        while ($k -and -not (Test-Path "$Root\$k")) {
            $known = $false
            foreach ($c in $script:State.CreatedKeys) { if ($c.Scope -eq $Scope -and $c.Key -eq $k) { $known = $true } }
            if (-not $known) { [void]$script:State.CreatedKeys.Add([pscustomobject]@{ Scope = $Scope; Key = $k }); $added = $true }
            $k = Split-Path $k -Parent
        }
        if ($added) { Save-Backup }
        New-Item -Path $path -Force -ErrorAction Stop | Out-Null
    }
    New-ItemProperty -Path $path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
}

function Set-Policy([string]$Key, [string]$Name, $Value, [string]$Type = 'DWord') {
    Set-RegValue -Scope 'HKLM' -Root 'HKLM:' -Key $Key -Name $Name -Value $Value -Type $Type
}

# Writes a browser policy list: values named 1, 2, 3, ... (e.g. URLBlocklist).
# Numbered entries beyond the new list (from an older, longer list) are removed, with backup.
function Set-RegList([string]$Scope, [string]$Root, [string]$Key, [string[]]$Items) {
    $Items = @($Items | Where-Object { $_ })
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Set-RegValue -Scope $Scope -Root $Root -Key $Key -Name "$($i + 1)" -Value $Items[$i] -Type 'String'
    }
    $path = "$Root\$Key"
    if (-not (Test-Path $path)) { return }
    $k = Get-Item -Path $path
    $names = $k.GetValueNames()
    $k.Close()
    foreach ($n in $names) {
        $num = 0
        if ([int]::TryParse($n, [ref]$num) -and $num -gt $Items.Count) {
            Backup-RegValue $Scope $Root $Key $n
            Remove-ItemProperty -Path $path -Name $n -ErrorAction Stop
        }
    }
}

function Set-PolicyList([string]$Key, [string[]]$Items) {
    Set-RegList -Scope 'HKLM' -Root 'HKLM:' -Key $Key -Items $Items
}

# Changes a service start type now (through the Service Control Manager) and keeps the
# original registry values so Undo can put them back (that part applies after restart).
function Set-ServiceStart([string]$Service, [ValidateSet('Manual', 'Disabled')][string]$StartupType) {
    $key = "SYSTEM\CurrentControlSet\Services\$Service"
    if (-not (Test-Path "HKLM:\$key")) { Write-Log "  service $Service is not on this PC - skipped"; return }
    Backup-RegValue 'HKLM' 'HKLM:' $key 'Start'
    Backup-RegValue 'HKLM' 'HKLM:' $key 'DelayedAutostart'
    try {
        Set-Service -Name $Service -StartupType $StartupType -ErrorAction Stop
    } catch {
        $code = @{ Manual = 3; Disabled = 4 }[$StartupType]
        New-ItemProperty -Path "HKLM:\$key" -Name 'Start' -Value $code -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    }
    Write-Log "  $Service -> $StartupType"
}

# ---------------------------------------------------------------- user profiles
# Visual effects are per-user settings. We open the registry of every local profile and of
# the Default profile (the template Windows copies for NEW accounts).

function Get-UserProfiles {
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' |
        Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' } |
        ForEach-Object { [pscustomobject]@{ Id = $_.PSChildName; Path = $_.GetValue('ProfileImagePath') } } |
        Where-Object { $_.Path -and (Test-Path -LiteralPath $_.Path) }
}

# Returns one object per profile: Root = registry path to use, or Failed = $true.
function Mount-UserHives {
    $default = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList').Default
    if (-not $default) { $default = Join-Path $env:SystemDrive 'Users\Default' }
    $list = @(Get-UserProfiles) + [pscustomobject]@{ Id = 'Default'; Path = $default }
    $hives = @()
    foreach ($p in $list) {
        $label = Split-Path $p.Path -Leaf
        if ($p.Id -ne 'Default' -and (Test-Path "Registry::HKEY_USERS\$($p.Id)")) {
            # User is signed in: the hive is already open.
            $hives += [pscustomobject]@{ Id = $p.Id; Label = $label; Root = "Registry::HKEY_USERS\$($p.Id)"; Mount = $null; Failed = $false }
            continue
        }
        $dat = Join-Path $p.Path 'NTUSER.DAT'
        if (-not (Test-Path -LiteralPath $dat)) { continue }
        $mount = "SchoolOpt_$($p.Id)"
        if (-not (Test-Path "Registry::HKEY_USERS\$mount")) {   # may still be open after a crashed run
            $null = & reg.exe load "HKU\$mount" "$dat" 2>&1
        }
        if (Test-Path "Registry::HKEY_USERS\$mount") {
            $hives += [pscustomobject]@{ Id = $p.Id; Label = $label; Root = "Registry::HKEY_USERS\$mount"; Mount = $mount; Failed = $false }
        } else {
            Write-Log "  could not open profile '$label' (in use?) - skipped" WARN
            $hives += [pscustomobject]@{ Id = $p.Id; Label = $label; Root = $null; Mount = $null; Failed = $true }
        }
    }
    $hives
}

function Dismount-UserHives($Hives) {
    foreach ($h in @($Hives | Where-Object { $_.Mount })) {
        $ok = $false
        for ($i = 0; $i -lt 5 -and -not $ok; $i++) {
            [gc]::Collect(); [gc]::WaitForPendingFinalizers()
            $null = & reg.exe unload "HKU\$($h.Mount)" 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            if (-not $ok) { Start-Sleep -Milliseconds 500 }
        }
        if (-not $ok) { Write-Log "  could not close profile '$($h.Label)'. RESTART before that user signs in." WARN }
    }
}

# ---------------------------------------------------------------- restore

# Turns a Scope into a registry root. Returns $null when the value must be skipped.
function Resolve-ScopeRoot([string]$Scope, $Hives) {
    if ($Scope -eq 'HKLM') { return 'HKLM:' }
    if ($Scope -eq 'HKCU') { return 'HKCU:' }
    $id = $Scope.Substring(5)
    $h  = @($Hives | Where-Object { $_.Id -eq $id })[0]
    if (-not $h)    { return $null }                      # profile was deleted: nothing to restore
    if ($h.Failed)  { throw "profile '$($h.Label)' could not be opened" }
    $h.Root
}

# Puts every saved registry value back, then removes keys we created (only if empty).
function Restore-Registry($Hives) {
    foreach ($e in $script:State.Registry) {
        try {
            $root = Resolve-ScopeRoot $e.Scope $Hives
            if (-not $root) { Write-Log "  profile for $($e.Scope) no longer exists - skipped $($e.Name)"; continue }
            $path = "$root\$($e.Key)"
            if ($e.Existed) {
                $v = $e.Value
                switch ($e.Type) {
                    'Binary'      { $v = [byte[]]@($v | Where-Object { $null -ne $_ }) }
                    'MultiString' { $v = [string[]]@($v | Where-Object { $null -ne $_ }) }
                    'DWord'       { $v = [int][long]$v }
                    'QWord'       { $v = [long]$v }
                    default       { if ($null -eq $v) { $v = '' } }
                }
                if (-not (Test-Path $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }
                New-ItemProperty -Path $path -Name $e.Name -Value $v -PropertyType $e.Type -Force -ErrorAction Stop | Out-Null
                Write-Log "  put back: $($e.Key)\$($e.Name)"
            } elseif (Test-Path $path) {
                $k = Get-Item -Path $path
                $has = $k.GetValueNames() -contains $e.Name
                $k.Close()
                if ($has) {
                    Remove-ItemProperty -Path $path -Name $e.Name -ErrorAction Stop
                    Write-Log "  removed:  $($e.Key)\$($e.Name)"
                }
            }
        } catch {
            Write-Log "  FAILED $($e.Scope) $($e.Key)\$($e.Name): $($_.Exception.Message)" ERROR
            $script:Failures++
        }
    }
    $keys = @($script:State.CreatedKeys | Sort-Object { $_.Key.Length } -Descending)
    foreach ($c in $keys) {
        try {
            $root = Resolve-ScopeRoot $c.Scope $Hives
            if (-not $root) { continue }
            $path = "$root\$($c.Key)"
            if (-not (Test-Path $path)) { continue }
            $k = Get-Item -Path $path
            $empty = ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0)
            $k.Close()
            if ($empty) { Remove-Item -Path $path -ErrorAction Stop; Write-Log "  removed empty key: $($c.Key)" }
        } catch {
            Write-Log "  could not remove key $($c.Key): $($_.Exception.Message)" WARN
        }
    }
}

# ---------------------------------------------------------------- cleanup

# Deletes files older than $Cutoff under $Root. Never follows junctions or symbolic links,
# so a link planted in a user's Temp folder cannot make this delete files elsewhere.
# Returns the number of bytes freed.
function Remove-OldFiles([string]$Root, [datetime]$Cutoff) {
    $freed = [long]0
    if (-not (Test-Path -LiteralPath $Root)) { return $freed }
    $rootInfo = New-Object IO.DirectoryInfo $Root
    if ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $freed }
    $stack = New-Object System.Collections.Stack
    $stack.Push($rootInfo)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try { $items = $dir.GetFileSystemInfos() } catch { continue }
        foreach ($i in $items) {
            if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($i -is [IO.DirectoryInfo]) { $stack.Push($i); continue }
            if ($i.LastWriteTime -ge $Cutoff) { continue }
            try {
                $len = $i.Length
                if ($i.IsReadOnly) { $i.IsReadOnly = $false }
                $i.Delete()
                $freed += $len
            } catch { }   # file in use: leave it
        }
    }
    $freed
}
