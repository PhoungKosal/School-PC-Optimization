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

function Initialize-Log([string]$Kind) {
    $dir = Join-Path $StateDir 'logs'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $script:LogFile = Join-Path $dir ('{0}_{1}_{2:yyyyMMdd-HHmmss}.txt' -f $env:COMPUTERNAME, $Kind, (Get-Date))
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

# ---------------------------------------------------------------- backup file
# backup.json keeps the ORIGINAL state of everything we change, so Undo can put it back.

function New-State {
    @{  Version = 2; Computer = $env:COMPUTERNAME; Created = (Get-Date).ToString('s')
        PowerScheme = $null; CreatedPowerScheme = $null; TimeZone = $null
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
        foreach ($n in 'Computer', 'Created', 'PowerScheme', 'CreatedPowerScheme', 'TimeZone') {
            if ($j.$n) { $s[$n] = $j.$n }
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
