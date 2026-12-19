# Shared helpers for Optimize.ps1 and Restore.ps1 (Windows PowerShell 5.1 compatible).

$KitRoot    = Split-Path $PSScriptRoot -Parent
$StateDir   = Join-Path $env:ProgramData 'SchoolPCOptimize'
$BackupFile = Join-Path $StateDir 'backup.json'
$script:Failures = 0

function Assert-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host 'Please run this as Administrator (double-click the .bat file).' -ForegroundColor Red
        exit 1
    }
}

# Logs go next to the kit (USB stick or shared folder) so you collect all PCs in one place.
# If that folder is read-only, they go to C:\ProgramData\SchoolPCOptimize\logs instead.
function Initialize-Log([string]$Kind) {
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    $dir = Join-Path $KitRoot 'logs'
    try {
        New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop | Out-Null
        $probe = Join-Path $dir '.write-test'
        Set-Content -Path $probe -Value 'x' -ErrorAction Stop
        Remove-Item $probe -ErrorAction SilentlyContinue
    } catch {
        $dir = Join-Path $StateDir 'logs'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $script:LogDir  = $dir
    $script:LogFile = Join-Path $dir ('{0}_{1}_{2:yyyyMMdd-HHmm}.txt' -f $env:COMPUTERNAME, $Kind, (Get-Date))
}

function Write-Log([string]$Msg, [string]$Level = 'INFO') {
    $line  = '{0:HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Msg
    $color = @{ INFO = 'Gray'; OK = 'Green'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    Write-Host $line -ForegroundColor $color
    Add-Content -Path $script:LogFile -Value $line
}

# Runs one step; a failure is logged and the next step still runs.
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

# ---------- Backup of original values (so Restore can undo everything) ----------

function Read-Backup {
    $s = @{ Created = (Get-Date).ToString('s'); PowerScheme = $null
            Registry = New-Object System.Collections.ArrayList }
    if (Test-Path $BackupFile) {
        $j = Get-Content $BackupFile -Raw | ConvertFrom-Json
        foreach ($r in @($j.Registry)) { if ($r) { [void]$s.Registry.Add($r) } }
        $s.PowerScheme = $j.PowerScheme
        $s.Created     = $j.Created
    }
    $script:State = $s
}

function Save-Backup {
    $json = $script:State | ConvertTo-Json -Depth 6
    Set-Content -Path $BackupFile -Value $json -Encoding UTF8
    # Extra copy next to the logs, in case the PC's disk is wiped later.
    Set-Content -Path (Join-Path $script:LogDir "$($env:COMPUTERNAME)_backup.json") -Value $json -Encoding UTF8
}

# Sets a registry value. The FIRST time a value is touched, its original state is saved,
# so running Optimize twice never overwrites the true original.
function Set-RegValue {
    param([string]$Scope, [string]$Root, [string]$Key, [string]$Name, $Value, [string]$Type = 'DWord')
    $path = "$Root\$Key"
    $id   = "$Scope|$Key|$Name"
    if (-not ($script:State.Registry | Where-Object { $_.Id -eq $id })) {
        $existed = $false; $old = $null; $kind = $null
        if (Test-Path $path) {
            $k = Get-Item -Path $path
            if ($k.GetValueNames() -contains $Name) {
                $existed = $true
                $old  = $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
                $kind = $k.GetValueKind($Name).ToString()
            }
            $k.Close()
        }
        [void]$script:State.Registry.Add([pscustomobject]@{
            Id = $id; Scope = $Scope; Key = $Key; Name = $Name; Existed = $existed; Value = $old; Type = $kind })
    }
    if (-not (Test-Path $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -Path $path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
}

function Set-Policy([string]$Key, [string]$Name, $Value, [string]$Type = 'DWord') {
    Set-RegValue -Scope 'HKLM' -Root 'HKLM:' -Key $Key -Name $Name -Value $Value -Type $Type
}

# Start: 2 = Automatic, 3 = Manual, 4 = Disabled. Takes full effect after restart.
function Set-ServiceStart([string]$Service, [int]$Start) {
    $key = "SYSTEM\CurrentControlSet\Services\$Service"
    if (-not (Test-Path "HKLM:\$key")) { Write-Log "  service $Service not present, skipped"; return }
    Set-Policy $key 'Start' $Start
}

# ---------- User profiles (visual effects are per-user settings) ----------

function Get-UserProfiles {
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' |
        Where-Object { $_.PSChildName -match '^S-1-5-21-[\d-]+$' } |
        ForEach-Object { [pscustomobject]@{ Id = $_.PSChildName; Path = $_.GetValue('ProfileImagePath') } } |
        Where-Object { $_.Path -and (Test-Path $_.Path) }
}

# Opens the registry of every local profile + the Default profile (used for NEW student accounts).
function Mount-UserHives {
    $list = @(Get-UserProfiles)
    $list += [pscustomobject]@{ Id = 'Default'; Path = (Join-Path $env:SystemDrive 'Users\Default') }
    $hives = @()
    foreach ($p in $list) {
        $label = Split-Path $p.Path -Leaf
        if ($p.Id -ne 'Default' -and (Test-Path "Registry::HKEY_USERS\$($p.Id)")) {
            $hives += [pscustomobject]@{ Id = $p.Id; Label = $label; Root = "Registry::HKEY_USERS\$($p.Id)"; Mount = $null }
            continue
        }
        $dat = Join-Path $p.Path 'NTUSER.DAT'
        if (-not (Test-Path $dat)) { continue }
        $mount = "SchoolOpt_$($p.Id)"
        $null = & reg.exe load "HKU\$mount" "$dat" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $hives += [pscustomobject]@{ Id = $p.Id; Label = $label; Root = "Registry::HKEY_USERS\$mount"; Mount = $mount }
        } else {
            Write-Log "  could not open profile '$label' (skipped)" WARN
        }
    }
    $hives
}

function Dismount-UserHives($Hives) {
    foreach ($h in @($Hives | Where-Object { $_.Mount })) {
        for ($i = 0; $i -lt 5; $i++) {
            [gc]::Collect(); [gc]::WaitForPendingFinalizers()
            $null = & reg.exe unload "HKU\$($h.Mount)" 2>$null
            if ($LASTEXITCODE -eq 0) { break }
            Start-Sleep -Milliseconds 500
        }
    }
}
