<#
  Simulated lab: runs the REAL Optimize.ps1 and Restore.ps1 from start to end as several cloned PCs.
  Nothing on this PC is changed: commands that change Windows are replaced by harmless stand-ins and
  registry writes go to HKCU:\Software\SchoolPCOptimizeSim (deleted at the end).
  Run as a NORMAL user:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-FullRun.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'scripts\Common.ps1')
if (Test-IsAdmin) { Write-Host 'Run this test as a normal user, not as administrator.' -ForegroundColor Red; exit 1 }

$work   = Join-Path $env:TEMP ('SchoolPCOptSim_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$kit    = Join-Path $work 'kit'
$logs   = Join-Path $kit 'logs'
$simReg = 'HKCU:\Software\SchoolPCOptimizeSim'
$ps     = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$script:Pass = 0; $script:Fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:Pass++; Write-Host "PASS  $Name" -ForegroundColor Green }
    else     { $script:Fail++; Write-Host "FAIL  $Name  $Detail" -ForegroundColor Red }
}

$stubs = @'

# ======== test stand-ins (only in the temporary copy) ========
$script:SimRoot = "HKCU:\Software\SchoolPCOptimizeSim\$env:SIM_ID"
$script:PcId    = $env:SIM_ID
$script:FwOn    = ($env:SIM_BROKEN -ne '1')
function Assert-Admin { }
function Protect-Folder([string]$Path) { [void][IO.Directory]::CreateDirectory($Path) }
function Get-MachineSid { 'S-1-5-21-1-2-3' }
function Set-Policy([string]$Key, [string]$Name, $Value, [string]$Type = 'DWord') { Set-RegValue -Scope 'HKLM' -Root $script:SimRoot -Key $Key -Name $Name -Value $Value -Type $Type }
function Set-PolicyList([string]$Key, [string[]]$Items) { Set-RegList -Scope 'HKLM' -Root $script:SimRoot -Key $Key -Items $Items }
function Resolve-ScopeRoot([string]$Scope, $Hives) { if ($Scope -ne 'HKLM') { throw "unexpected scope $Scope" }; $script:SimRoot }
function Set-ServiceStart([string]$Service, [string]$StartupType) { Write-Log "  (simulated) $Service -> $StartupType" }
function Mount-UserHives { }
function Dismount-UserHives($Hives) { }
function Remove-OldFiles([string]$Root, [datetime]$Cutoff) { [long]0 }
function Set-TimeZone { }
function Start-Service { }
function Stop-Service { }
function Restart-Service { }
function w32tm { $global:LASTEXITCODE = 0 }
function netsh { $script:FwOn = $true; $global:LASTEXITCODE = 0 }
function powercfg { $global:LASTEXITCODE = 0; 'GUID: 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' }
function Get-DefragTask { [pscustomobject]@{ Enabled = ($env:SIM_BROKEN -ne '1') } }
function Get-FirewallState {
    foreach ($n in 'Domain', 'Private', 'Public') { [pscustomobject]@{ Name = $n; Key = 'StandardProfile'; On = ($n -ne 'Private' -or $script:FwOn) } }
}
if ($env:SIM_BROKEN -eq '1') {      # the damaged-WMI lab PC
    function Get-Partition    { [CmdletBinding()]param($DriveLetter) throw 'Invalid namespace' }
    function Get-PhysicalDisk { [CmdletBinding()]param() throw 'Invalid namespace' }
    function Get-Volume       { [CmdletBinding()]param($DriveLetter) throw 'Invalid namespace' }
    function Get-DOConfig     { [CmdletBinding()]param() throw 'Invalid namespace' }
    function Get-MissingWmi   { 'Storage', 'TaskScheduler' }
}
'@

# Runs one script as a simulated PC in its own process. Returns exit code and output.
function Invoke-Pc([string]$Script, [string]$Id, [string]$Name = 'DESKTOP-CLONE', [switch]$Broken) {
    $saved = $env:ProgramData, $env:COMPUTERNAME
    try {
        $env:SIM_ID = $Id; $env:SIM_BROKEN = "$([int][bool]$Broken)"
        $env:ProgramData = Join-Path $work "pc_$Id"; $env:COMPUTERNAME = $Name
        $ErrorActionPreference = 'Continue'
        $out = & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $kit "scripts\$Script") 2>&1 | Out-String -Width 400
        [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
    } finally {
        $env:ProgramData = $saved[0]; $env:COMPUTERNAME = $saved[1]
        Remove-Item Env:SIM_ID, Env:SIM_BROKEN -ErrorAction SilentlyContinue
    }
}
function Get-Count([string]$Id) { @(Get-ChildItem "$simReg\$Id" -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.ValueCount -gt 0 }).Count }

try {
    New-Item -ItemType Directory -Path $logs | Out-Null
    Copy-Item (Join-Path $root 'scripts') $kit -Recurse
    Add-Content (Join-Path $kit 'scripts\Common.ps1') $stubs -Encoding ASCII
    # leftovers of the older kit version: one row/backup shared by all clones
    Set-Content "$logs\inventory_DESKTOP-CLONE.csv" "`"Computer`",`"FreeGB_C`"`r`n`"DESKTOP-CLONE`",`"0`""
    Set-Content "$logs\DESKTOP-CLONE_backup.json" '{"Version":2,"Computer":"DESKTOP-CLONE","Registry":[],"CreatedKeys":[]}'

    $a = Invoke-Pc 'Optimize.ps1' 'AAA1111'
    Check 'PC A: optimize without errors' ($a.Code -eq 0 -and $a.Out -notmatch '\[ERROR\]') $a.Out
    $b = Invoke-Pc 'Optimize.ps1' 'BBB2222' -Broken
    Check 'PC B (damaged WMI, firewall off, defrag off): no errors' ($b.Code -eq 0 -and $b.Out -notmatch '\[ERROR\]') $b.Out
    Check 'PC B: damaged WMI is reported'        ($b.Out -match 'WMI\) is damaged')
    Check 'PC B: firewall turned on'             ($b.Out -match "'Private' was OFF - turned on")
    Check 'PC B: defrag turned on'               ($b.Out -match 'was off - turned on')
    Check 'PC B: no PowerShell error text'       ($b.Out -notmatch 'CategoryInfo') $b.Out
    Check 'PC A: no PowerShell error text'       ($a.Out -notmatch 'CategoryInfo') $a.Out
    Check 'PC B: warned about cloned name + SID' ($b.Out -match 'Same computer name' -and $b.Out -match 'without Sysprep')

    $inv = @(Import-Csv "$logs\inventory.csv")
    $rowB = $inv | Where-Object { $_.PcId -eq 'BBB2222' }
    Check 'inventory has one row per cloned PC'  ($inv.Count -eq 2 -and @($inv.PcId | Select-Object -Unique).Count -eq 2) "rows=$($inv.Count)"
    Check 'PC B: real free space, not 0'         ([double]$rowB.FreeGB_C -gt 0) $rowB.FreeGB_C
    Check 'PC B: disk model found without Storage cmdlets' ($rowB.DiskModel -and $rowB.DiskModel -ne 'Unknown') $rowB.DiskModel
    Check 'each PC has its own USB backup'       ((Test-Path "$logs\DESKTOP-CLONE_AAA1111_backup.json") -and (Test-Path "$logs\DESKTOP-CLONE_BBB2222_backup.json"))
    $ff = Get-ItemProperty "$simReg\AAA1111\SOFTWARE\Policies\Mozilla\Firefox\WebsiteFilter\Block"
    Check 'Firefox block list written'           ($ff.'1' -eq '*://*.youtube.com/*') $ff.'1'
    $cr = Get-ItemProperty "$simReg\AAA1111\SOFTWARE\Policies\Google\Chrome\URLBlocklist"
    Check 'Chrome block list still written'      ($cr.'1' -eq 'youtube.com')

    $a2 = Invoke-Pc 'Optimize.ps1' 'AAA1111' -Name 'LAB-01'
    Check 'PC A renamed + re-run: no errors'     ($a2.Code -eq 0 -and $a2.Out -match 'Earlier run found') "code $($a2.Code): $($a2.Out)"
    $inv = @(Import-Csv "$logs\inventory.csv")
    Check 'renamed PC is not listed twice'       ($inv.Count -eq 2 -and @($inv | Where-Object { $_.Computer -eq 'LAB-01' }).Count -eq 1)
    Check 'renamed PC: no name warning any more' ($a2.Out -notmatch 'Same computer name')

    $c = Invoke-Pc 'Restore.ps1' 'CCC3333'
    Check "PC C (never optimized) does NOT use another clone's backup" ($c.Code -eq 1 -and $c.Out -match 'No usable backup') $c.Out

    Remove-Item (Join-Path $work 'pc_AAA1111\SchoolPCOptimize\backup.json')     # lost on the PC -> USB copy
    $ua = Invoke-Pc 'Restore.ps1' 'AAA1111' -Name 'LAB-01'
    Check 'PC A: undo from its own USB copy'     ($ua.Code -eq 0 -and $ua.Out -match 'LAB-01_AAA1111_backup') $ua.Out
    Check 'PC A: everything removed again'       ((Get-Count 'AAA1111') -eq 0) "left=$(Get-Count 'AAA1111')"
    Check 'PC B: untouched by undo on PC A'      ((Get-Count 'BBB2222') -gt 5)
    $ub = Invoke-Pc 'Restore.ps1' 'BBB2222' -Name 'LAB-02' -Broken
    Check 'PC B: undo works after a rename'      ($ub.Code -eq 0 -and $ub.Out -match 'weekly defrag turned off again') $ub.Out
}
catch {
    $script:Fail++
    Write-Host "FAIL  unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)" -ForegroundColor Red
}
finally {
    if (Test-Path $simReg) { Remove-Item $simReg -Recurse -Force }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ''
Write-Host "$script:Pass passed, $script:Fail failed" -ForegroundColor $(if ($script:Fail) { 'Red' } else { 'Green' })
if ($script:Fail) { exit 1 } else { exit 0 }
