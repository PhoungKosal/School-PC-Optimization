<#
  Self-test for the kit. Needs NO administrator rights and changes nothing on the PC except a
  throw-away registry key (HKCU:\Software\SchoolPCOptimizeTest) and a temp folder, both deleted at the end.
  Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Kit.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'scripts\Common.ps1')

$work = Join-Path $env:TEMP ("SchoolPCOptTest_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
$BackupFile      = Join-Path $work 'backup.json'     # redirect the real backup path
$script:LogFile  = Join-Path $work 'test.log'
$regKey          = 'Software\SchoolPCOptimizeTest'
$regPath         = "HKCU:\$regKey"
$script:Pass = 0; $script:Fail = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:Pass++; Write-Host "PASS  $Name" -ForegroundColor Green }
    else     { $script:Fail++; Write-Host "FAIL  $Name  $Detail" -ForegroundColor Red }
}
function Get-Raw([string]$Path, [string]$Name) {
    $k = Get-Item $Path
    try {
        if ($k.GetValueNames() -notcontains $Name) { return $null }
        [pscustomobject]@{ Value = $k.GetValue($Name, $null, 'DoNotExpandEnvironmentNames'); Kind = $k.GetValueKind($Name).ToString() }
    } finally { $k.Close() }
}
function Same($a, $b) { (($a | ForEach-Object { "$_" }) -join ',') -eq (($b | ForEach-Object { "$_" }) -join ',') }

try {
    # ------------------------------------------------------------ 1. static checks
    foreach ($f in Get-ChildItem (Join-Path $root 'scripts\*.ps1'), (Join-Path $root 'tests\*.ps1')) {
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
        Check "parse $($f.Name)" ($errs.Count -eq 0) ($errs -join '; ')
        $bytes = [IO.File]::ReadAllBytes($f.FullName)
        Check "ASCII only $($f.Name)" (-not ($bytes | Where-Object { $_ -gt 127 } | Select-Object -First 1))
    }
    foreach ($b in Get-ChildItem (Join-Path $root '*.bat')) {
        $t = [IO.File]::ReadAllText($b.FullName)
        Check "CRLF line endings $($b.Name)" (($t -split "`r`n").Count -eq ($t -split "`n").Count)
    }

    # ------------------------------------------------------------ 2. backup + restore round trip
    if (Test-Path $regPath) { Remove-Item $regPath -Recurse -Force }
    New-Item $regPath -Force | Out-Null
    $orig = [ordered]@{
        D    = @{ V = 5;                         T = 'DWord' }
        DNeg = @{ V = -1;                        T = 'DWord' }       # 0xFFFFFFFF
        S    = @{ V = 'hello';                   T = 'String' }
        E    = @{ V = '%SystemRoot%\Temp';       T = 'ExpandString' }
        B    = @{ V = [byte[]](0x9E, 0x1E, 0x07, 0x80); T = 'Binary' }
        B0   = @{ V = [byte[]]@();               T = 'Binary' }
        M    = @{ V = [string[]]('a', 'b c');     T = 'MultiString' }
        M1   = @{ V = [string[]]('only');         T = 'MultiString' }
        Q    = @{ V = [long]5000000000;          T = 'QWord' }
    }
    foreach ($n in $orig.Keys) { New-ItemProperty -Path $regPath -Name $n -Value $orig[$n].V -PropertyType $orig[$n].T | Out-Null }

    $script:State = New-State
    $u = @{ Scope = 'HKCU'; Root = 'HKCU:' }
    # first "optimize" run
    Set-RegValue @u -Key $regKey -Name 'D'    -Value 1
    Set-RegValue @u -Key $regKey -Name 'DNeg' -Value 0
    Set-RegValue @u -Key $regKey -Name 'S'    -Value 'changed' -Type String
    Set-RegValue @u -Key $regKey -Name 'E'    -Value 'x' -Type ExpandString
    Set-RegValue @u -Key $regKey -Name 'B'    -Value ([byte[]](0x90, 0x12)) -Type Binary
    Set-RegValue @u -Key $regKey -Name 'B0'   -Value ([byte[]](1)) -Type Binary
    Set-RegValue @u -Key $regKey -Name 'M'    -Value ([string[]]'z') -Type MultiString
    Set-RegValue @u -Key $regKey -Name 'M1'   -Value ([string[]]'z') -Type MultiString
    Set-RegValue @u -Key $regKey -Name 'Q'    -Value 1 -Type QWord
    Set-RegValue @u -Key $regKey -Name 'New'  -Value 7                       # value that did not exist
    Set-RegValue @u -Key "$regKey\Sub\Deep" -Name 'X' -Value 1               # keys that did not exist
    Set-RegValue @u -Key "$regKey\Keep\Deep" -Name 'X' -Value 1
    Check 'backup file written during run' (Test-Path $BackupFile)
    Check 'values changed' ((Get-Raw $regPath 'D').Value -eq 1 -and (Get-Raw "$regPath\Sub\Deep" 'X').Value -eq 1)

    # second run in a "new process" with other values: originals must NOT be overwritten
    $script:State = $null
    Read-Backup
    Set-RegValue @u -Key $regKey -Name 'D' -Value 2
    Set-RegValue @u -Key $regKey -Name 'New' -Value 8
    Check 'second run keeps one backup entry per value' (@($script:State.Registry | Where-Object { $_.Name -eq 'D' }).Count -eq 1)
    Check 'second run keeps the true original' ((Find-BackupEntry "HKCU|$regKey|D").Value -eq 5)

    # something else writes into a key we created: Undo must keep that key
    New-ItemProperty -Path "$regPath\Keep" -Name 'Foreign' -Value 1 -PropertyType DWord | Out-Null

    # Undo in a "new process"
    $script:State = $null
    Read-Backup
    $script:Failures = 0
    Restore-Registry $null
    Check 'restore reported no failures' ($script:Failures -eq 0)
    foreach ($n in $orig.Keys) {
        $r = Get-Raw $regPath $n
        Check "restored $n ($($orig[$n].T))" ($r -and $r.Kind -eq $orig[$n].T -and (Same $r.Value $orig[$n].V)) "got kind=$($r.Kind) value=$($r.Value -join ',')"
    }
    Check 'value that did not exist is removed' ($null -eq (Get-Raw $regPath 'New'))
    Check 'created empty keys are removed' (-not (Test-Path "$regPath\Sub"))
    Check 'created key with foreign value is kept' ((Test-Path "$regPath\Keep") -and -not (Test-Path "$regPath\Keep\Deep"))
    Check 'pre-existing key is kept' (Test-Path $regPath)

    # ------------------------------------------------------------ 2b. browser policy lists (URLBlocklist style)
    Remove-Item $BackupFile -Force
    $listKey = "$regKey\URLBlocklist"; $listPath = "HKCU:\$listKey"
    New-Item $listPath -Force | Out-Null
    foreach ($p in @(@('1', 'old1'), @('2', 'old2'), @('3', 'old3'), @('Other', 'keep'))) {
        New-ItemProperty -Path $listPath -Name $p[0] -Value $p[1] -PropertyType String | Out-Null
    }
    $script:State = New-State
    Set-RegList -Scope 'HKCU' -Root 'HKCU:' -Key $listKey -Items @('a.com', 'b.com')
    Check 'list written'                  ((Get-Raw $listPath '1').Value -eq 'a.com' -and (Get-Raw $listPath '2').Value -eq 'b.com')
    Check 'old extra list entry removed'  ($null -eq (Get-Raw $listPath '3'))
    Check 'non-numbered value untouched'  ((Get-Raw $listPath 'Other').Value -eq 'keep')
    $script:State = $null; Read-Backup                        # second run, shorter list
    Set-RegList -Scope 'HKCU' -Root 'HKCU:' -Key $listKey -Items @('x.com')
    Check 'shorter list on re-run'        ((Get-Raw $listPath '1').Value -eq 'x.com' -and $null -eq (Get-Raw $listPath '2'))
    Set-RegList -Scope 'HKCU' -Root 'HKCU:' -Key "$regKey\NewList" -Items @('y.com')
    $script:State = $null; Read-Backup; $script:Failures = 0
    Restore-Registry $null
    Check 'list restore: no failures'     ($script:Failures -eq 0)
    Check 'original list put back'        ((Get-Raw $listPath '1').Value -eq 'old1' -and (Get-Raw $listPath '2').Value -eq 'old2' -and (Get-Raw $listPath '3').Value -eq 'old3')
    Check 'new list key removed on undo'  (-not (Test-Path "HKCU:\$regKey\NewList"))

    # ------------------------------------------------------------ 2c. the real block list in Optimize.ps1
    $opt = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts\Optimize.ps1'), [ref]$null, [ref]$null)
    $assign = $opt.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$BlockedSites' }, $true)
    $sites = @(& ([scriptblock]::Create($assign.Right.Extent.Text)))
    Check "block list is a flat list of $($sites.Count) sites" ($sites.Count -gt 20 -and -not ($sites | Where-Object { $_ -isnot [string] }))
    Check 'block list has YouTube, TikTok, Roblox' (($sites -contains 'youtube.com') -and ($sites -contains 'tiktok.com') -and ($sites -contains 'roblox.com'))
    Check 'block list has no duplicates or http://' ((@($sites | Select-Object -Unique).Count -eq $sites.Count) -and -not ($sites | Where-Object { $_ -match '\s|^https?://' }))

    # ------------------------------------------------------------ 2d. Firefox policies
    Check 'firefox pattern: domain'        ((ConvertTo-FirefoxPattern 'YouTube.com') -eq '*://*.youtube.com/*')
    Check 'firefox pattern: path'          ((ConvertTo-FirefoxPattern 'mozilla.org/firefox') -eq '*://*.mozilla.org/firefox*')
    Check 'firefox pattern: empty'         ($null -eq (ConvertTo-FirefoxPattern ' '))
    $ffAll = @($sites | ForEach-Object { ConvertTo-FirefoxPattern $_ })
    Check 'firefox patterns for the real list' ($ffAll.Count -eq $sites.Count -and -not ($ffAll | Where-Object { $_ -notmatch '^\*://\*\.[a-z0-9.-]+/\S*\*$' }))
    $extJson = $opt.Find({ param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -like '*installation_mode*' }, $true).Value
    $ext = $extJson | ConvertFrom-Json
    Check 'firefox ExtensionSettings is valid JSON' ($ext.'*'.installation_mode -eq 'allowed' -and @($ext.'*'.allowed_types) -contains 'locale')
    Check 'firefox ExtensionSettings never deletes installed add-ons' ($extJson -notmatch '"blocked"')

    # ------------------------------------------------------------ 2e. PC identity + backup format
    $id1 = Get-HardwareId; $id2 = Get-HardwareId
    Check "hardware ID '$id1' is safe for file names and stable" ($id1 -match '^[A-Za-z0-9-]{1,40}$' -and $id1 -eq $id2)
    Check 'kit prefix = name + hardware ID' ((Get-KitPrefix 'ABC') -eq "$($env:COMPUTERNAME)_ABC")
    Set-Content -Path $BackupFile -Value '{"Version":2,"Computer":"X","Registry":[{"Id":"a","Scope":"HKLM","Key":"k","Name":"n","Existed":false}]}'
    Read-Backup
    Check 'old backup without hardware ID reads as none' ($null -eq $script:State.HardwareId -and $script:State.Registry.Count -eq 1)
    $script:State.HardwareId = 'SER-123'; Save-Backup; $script:State = $null; Read-Backup
    Check 'hardware ID saved in backup' ($script:State.HardwareId -eq 'SER-123')
    Remove-Item $BackupFile -Force

    # ------------------------------------------------------------ 2f. inventory with cloned PCs (same name)
    $inv = Join-Path $work 'inv'; New-Item -ItemType Directory -Path $inv | Out-Null
    [pscustomobject]@{ Computer = 'LAB-1'; Model = 'old' } | Export-Csv "$inv\inventory_LAB-1.csv" -NoTypeInformation           # old kit
    [pscustomobject]@{ Computer = 'LAB-9'; Model = 'old9' } | Export-Csv "$inv\inventory_LAB-9.csv" -NoTypeInformation          # old kit, not re-run
    [pscustomobject]@{ Computer = 'LAB-1'; HardwareId = 'AAA'; Model = 'a' } | Export-Csv "$inv\inventory_LAB-1_AAA.csv" -NoTypeInformation
    [pscustomobject]@{ Computer = 'LAB-1'; HardwareId = 'BBB'; Model = 'b' } | Export-Csv "$inv\inventory_LAB-1_BBB.csv" -NoTypeInformation
    Set-Content "$inv\inventory_broken.csv" -Value ''
    $rows = @(Merge-Inventory @(Get-ChildItem "$inv\*.csv" | ForEach-Object { $_.FullName }))
    Check 'inventory keeps both cloned PCs' (@($rows | Where-Object { $_.Computer -eq 'LAB-1' }).Count -eq 2)
    Check 'inventory drops replaced old row, keeps old-only PC' (-not ($rows | Where-Object { $_.Model -eq 'old' }) -and ($rows | Where-Object { $_.Model -eq 'old9' }))
    Check 'inventory has fixed columns' ((@($rows[0].PSObject.Properties.Name) -join ',') -eq ($InventoryColumns -join ','))
    Check 'same-name PC detected'          ((@(Find-SameNamePCs $rows 'LAB-1' 'AAA') -join ',') -eq 'BBB')
    Check 'no false same-name warning'     (@(Find-SameNamePCs $rows 'LAB-9' 'ZZZ').Count -eq 0)

    # ------------------------------------------------------------ 2g. Windows support dates
    Check '23H2 Pro support ended 2025-11-11'   ((Get-WindowsSupportEnd '23H2' 'Professional') -eq [datetime]'2025-11-11')
    Check '23H2 Education ends 2026-11-10'      ((Get-WindowsSupportEnd '23H2' 'Education') -eq [datetime]'2026-11-10')
    Check '24H2 Home ends 2026-10-13'           ((Get-WindowsSupportEnd '24H2' 'Core') -eq [datetime]'2026-10-13')
    Check 'LTSC and unknown versions: no date'  ($null -eq (Get-WindowsSupportEnd '24H2' 'EnterpriseS') -and $null -eq (Get-WindowsSupportEnd '99H9' 'Professional'))

    # ------------------------------------------------------------ 2h. settings defaults (safe out of the box)
    $cfgAst = $opt.Find({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Config' }, $true)
    $cfg = & ([scriptblock]::Create($cfgAst.Right.Extent.Text))
    foreach ($k in 'RemoveGameApps', 'UninstallFirefox', 'EnablePrivateFirewall', 'RepairWmiRepository') {
        Check "setting $k is OFF by default" ($cfg.ContainsKey($k) -and $cfg[$k] -eq $false)
    }
    foreach ($k in 'RenamePCs', 'AskNameIfMissing', 'CheckWmiRepository', 'WarnAnyDesk', 'WarnAdminAccounts') {
        Check "setting $k exists" ($cfg.ContainsKey($k) -and $cfg[$k] -is [bool])
    }
    Check "TargetWindowsVersion is '25H2'" ($cfg.TargetWindowsVersion -eq '25H2')

    # ------------------------------------------------------------ 2i. PC names list
    foreach ($n in 'LAB-01', 'A', 'PC7', 'LAB-0123456789A') { Check "valid PC name '$n'" (Test-PcName $n) }
    foreach ($n in '', '123', '-LAB', 'LAB-', 'LAB-01234567890A', 'LAB_01', 'LAB 01', 'LAB.01') { Check "invalid PC name '$n'" (-not (Test-PcName $n)) }
    Check 'serial clean-up' ((ConvertTo-SerialKey ' 7xk-2 ') -eq '7XK-2')
    $nl = Join-Path $work 'names.csv'
    Check 'missing names list is fine' ((Read-PcNameList $nl).Exists -eq $false -and (Read-PcNameList $nl).Errors.Count -eq 0)
    Set-Content $nl -Value "Serial,NewName`r`n 7xk2lm3 , LAB-01`r`n,`r`n9QP4RT1,LAB-02"
    $r = Read-PcNameList $nl
    Check 'names list read (serial cleaned, empty line skipped)' ($r.Errors.Count -eq 0 -and $r.Map['7XK2LM3'] -eq 'LAB-01' -and $r.Map['9QP4RT1'] -eq 'LAB-02' -and $r.Map.Count -eq 2)
    Set-Content $nl -Value "Serial,NewName`r`nA1,LAB-01`r`na1,LAB-02`r`nB2,lab-01`r`nC3,BAD_NAME`r`n,LAB-09"
    $r = Read-PcNameList $nl
    Check "names list errors found ($($r.Errors.Count))" ($r.Errors.Count -eq 4 -and ($r.Errors -join ' ') -match 'listed twice' -and ($r.Errors -join ' ') -match 'used twice' -and ($r.Errors -join ' ') -match 'not a valid' -and ($r.Errors -join ' ') -match 'serial is missing')
    Set-Content $nl -Value "PC,Name`r`nA1,LAB-01"
    Check 'names list with wrong header is an error' ((Read-PcNameList $nl).Errors.Count -eq 1)
    $kitList = Read-PcNameList (Join-Path $root 'pc-names.csv')
    Check 'pc-names.csv in the kit is valid' ($kitList.Exists -and $kitList.Errors.Count -eq 0)

    # ------------------------------------------------------------ 2j. rename + Undo decisions
    Check 'undo: never renamed'          ((Get-RenameBackAction $null $null 'X') -eq 'none')
    Check 'undo: rename back'            ((Get-RenameBackAction 'DESKTOP-1' 'LAB-01' 'LAB-01') -eq 'rename')
    Check 'undo: name already back'      ((Get-RenameBackAction 'DESKTOP-1' 'LAB-01' 'desktop-1') -eq 'none')
    Check 'undo: renamed again by hand'  ((Get-RenameBackAction 'DESKTOP-1' 'LAB-01' 'ROOM2-PC') -eq 'changed')
    $st = @{ Computer = 'DESKTOP-1'; HardwareId = 'SER1'; RenamedTo = 'LAB-01'; OriginalComputerName = 'DESKTOP-1' }
    Check 'undo accepts backup after rename'      (Test-BackupBelongsHere $st 'LAB-01' 'SER1')
    Check 'undo accepts same hardware, any name'  (Test-BackupBelongsHere $st 'OTHER' 'SER1')
    Check 'undo accepts cloned disk, same name'   (Test-BackupBelongsHere $st 'DESKTOP-1' 'SER2')
    Check 'undo refuses other PC'                 (-not (Test-BackupBelongsHere $st 'LAB-07' 'SER2'))
    Check 'undo accepts old backup without name'  (Test-BackupBelongsHere @{ Computer = $null } 'X' 'Y')
    Set-Content -Path $BackupFile -Value '{"Version":3,"Computer":"D1","HardwareId":"S1","OriginalComputerName":"D1","RenamedTo":"LAB-01","FirewallPrivateOriginal":0,"Registry":[]}'
    $script:State = $null; Read-Backup
    Check 'backup keeps rename + firewall (0 is not lost)' ($script:State.OriginalComputerName -eq 'D1' -and $script:State.RenamedTo -eq 'LAB-01' -and $null -ne $script:State.FirewallPrivateOriginal -and [int]$script:State.FirewallPrivateOriginal -eq 0)
    Save-Backup; $script:State = $null; Read-Backup
    Check 'backup round trip keeps them' ($script:State.RenamedTo -eq 'LAB-01' -and [int]$script:State.FirewallPrivateOriginal -eq 0)
    Remove-Item $BackupFile -Force
    $script:State = New-State
    Check 'new backup: firewall not touched = null' ($null -eq $script:State.FirewallPrivateOriginal)

    # ------------------------------------------------------------ 2k. Windows version target
    Check '23H2 older than 25H2'   ((Compare-WindowsVersion '23H2' '25H2') -eq -1)
    Check '25H2 equals 25h2'       ((Compare-WindowsVersion '25H2' '25h2') -eq 0)
    Check '26H1 newer than 25H2'   ((Compare-WindowsVersion '26H1' '25H2') -eq 1)
    Check 'odd version: no answer' ($null -eq (Compare-WindowsVersion '' '25H2'))

    # ------------------------------------------------------------ 2l. inventory: renamed PC, AnyDesk clones
    $inv2 = Join-Path $work 'inv2'; New-Item -ItemType Directory -Path $inv2 | Out-Null
    [pscustomobject]@{ Computer = 'DESKTOP-1'; HardwareId = 'S1'; CheckedOn = '2026-12-19 16:00'; AnyDeskId = '111' } | Export-Csv "$inv2\inventory_DESKTOP-1_S1.csv" -NoTypeInformation
    [pscustomobject]@{ Computer = 'LAB-01';    HardwareId = 'S1'; CheckedOn = '2026-12-20 09:00'; AnyDeskId = '111' } | Export-Csv "$inv2\inventory_LAB-01_S1.csv" -NoTypeInformation
    [pscustomobject]@{ Computer = 'DESKTOP-1'; HardwareId = 'S2'; CheckedOn = '2026-12-20 09:05'; AnyDeskId = '111' } | Export-Csv "$inv2\inventory_DESKTOP-1_S2.csv" -NoTypeInformation
    $rows2 = @(Merge-Inventory @(Get-ChildItem "$inv2\*.csv" | ForEach-Object { $_.FullName }))
    Check 'renamed PC listed once, newest name' (@($rows2 | Where-Object { $_.HardwareId -eq 'S1' }).Count -eq 1 -and ($rows2 | Where-Object { $_.HardwareId -eq 'S1' }).Computer -eq 'LAB-01')
    Check 'same AnyDesk ID on another PC found' ((@(Find-SameAnyDeskId $rows2 '111' 'S1') -join ',') -eq 'DESKTOP-1 (S2)')
    Check 'no AnyDesk ID: no warning'          (@(Find-SameAnyDeskId $rows2 '' 'S1').Count -eq 0)
    $adDir = Join-Path $work 'anydesk'; New-Item -ItemType Directory -Path $adDir | Out-Null
    Set-Content "$adDir\system.conf" -Value "ad.anynet.alias=x`r`nad.anynet.id=123456789`r`nad.other=1"
    Check 'AnyDesk ID read from system.conf' ((Get-AnyDeskInfo $adDir).Id -eq '123456789')
    Check 'no AnyDesk config: no ID'         ((Get-AnyDeskInfo (Join-Path $work 'nope')).Id -eq '')

    # ------------------------------------------------------------ 3. damaged backup must stop the run
    Set-Content -Path $BackupFile -Value '{ this is not json'
    $threw = $false; try { Read-Backup } catch { $threw = $true }
    Check 'damaged backup is detected' $threw
    Set-Content -Path $BackupFile -Value ''
    $threw = $false; try { Read-Backup } catch { $threw = $true }
    Check 'empty backup is detected' $threw

    # ------------------------------------------------------------ 4. scope resolution
    Check 'scope HKLM' ((Resolve-ScopeRoot 'HKLM' $null) -eq 'HKLM:')
    $hv = @([pscustomobject]@{ Id = 'S-1'; Label = 'a'; Root = 'Registry::HKEY_USERS\S-1'; Failed = $false },
            [pscustomobject]@{ Id = 'S-2'; Label = 'b'; Root = $null; Failed = $true })
    Check 'scope of open profile'    ((Resolve-ScopeRoot 'USER:S-1' $hv) -eq 'Registry::HKEY_USERS\S-1')
    Check 'scope of deleted profile' ($null -eq (Resolve-ScopeRoot 'USER:S-9' $hv))
    $threw = $false; try { Resolve-ScopeRoot 'USER:S-2' $hv } catch { $threw = $true }
    Check 'scope of unopenable profile is an error (keeps backup)' $threw

    # ------------------------------------------------------------ 5. temp cleanup is safe
    $t = Join-Path $work 'temp'; $prot = Join-Path $work 'protected'
    New-Item -ItemType Directory -Path "$t\sub", $prot | Out-Null
    $old = (Get-Date).AddDays(-30)
    foreach ($p in "$t\old.tmp", "$t\sub\old2.tmp", "$t\ro.tmp", "$t\new.tmp", "$prot\important.doc") { Set-Content $p ('x' * 1000) }
    foreach ($p in "$t\old.tmp", "$t\sub\old2.tmp", "$t\ro.tmp", "$prot\important.doc") { (Get-Item $p).LastWriteTime = $old }
    (Get-Item "$t\ro.tmp").IsReadOnly = $true
    $null = cmd /c mklink /J "$t\link" "$prot" 2>&1
    Check 'test junction created' (Test-Path "$t\link\important.doc")
    $freed = Remove-OldFiles -Root $t -Cutoff (Get-Date).AddDays(-7)
    Check 'old files deleted'           (-not (Test-Path "$t\old.tmp") -and -not (Test-Path "$t\sub\old2.tmp"))
    Check 'old read-only file deleted'  (-not (Test-Path "$t\ro.tmp"))
    Check 'new file kept'               (Test-Path "$t\new.tmp")
    Check 'junction NOT followed'       (Test-Path "$prot\important.doc")
    Check 'freed bytes counted'         ($freed -ge 3000) "freed=$freed"
    Check 'missing folder is fine'      ((Remove-OldFiles -Root "$work\nope" -Cutoff (Get-Date)) -eq 0)

    # ------------------------------------------------------------ 5b. full Undo run (Restore.ps1) in a sandbox
    # The real Restore.ps1 runs in its own PowerShell process. A stand-in Common.ps1 loads the real
    # one, then points all paths to a temp folder and replaces what needs admin rights (renaming,
    # firewall) with fakes that write down what they were asked to do. Only HKCU test values are used.
    $sb = Join-Path $work 'undo'; $sbLogs = Join-Path $sb 'kit\logs'
    New-Item -ItemType Directory -Path "$sb\scripts", $sbLogs | Out-Null
    Copy-Item (Join-Path $root 'scripts\Restore.ps1') "$sb\scripts\Restore.ps1"
    $realCommon = Join-Path $root 'scripts\Common.ps1'
    @"
. '$realCommon'
`$StateDir = '$sb\state'; `$BackupFile = '$sb\state\backup.json'; `$KitLogDir = '$sbLogs'
function Assert-Admin { }
function Get-HardwareId { 'SER1' }
function Get-PendingComputerName { 'LAB-01' }
function Get-PrivateFirewallState { 1 }
function Set-PcName([string]`$Name) { Add-Content '$sb\actions.txt' "rename `$Name" }
function Set-PrivateFirewallState([string]`$State) { Add-Content '$sb\actions.txt' "firewall `$State" }
"@ | Set-Content "$sb\scripts\Common.ps1"
    function New-UndoBackup([string]$Path, [string]$Hw, [string]$Value) {
        New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
        if (Test-Path $regPath) { Remove-Item $regPath -Recurse -Force }
        New-Item $regPath -Force | Out-Null
        New-ItemProperty -Path $regPath -Name 'V' -Value 99 -PropertyType DWord | Out-Null      # "changed by Optimize"
        $b = [ordered]@{ Version = 3; Computer = 'DESKTOP-1'; HardwareId = $Hw; Created = '2026-12-20T09:00:00'
            OriginalComputerName = 'DESKTOP-1'; RenamedTo = 'LAB-01'; FirewallPrivateOriginal = 0; TimeZone = (Get-TimeZone).Id
            CreatedKeys = @(); Registry = @([ordered]@{ Id = "HKCU|$regKey|V"; Scope = 'HKCU'; Key = $regKey; Name = 'V'; Existed = $true; Value = [int]$Value; Type = 'DWord' }) }
        $b | ConvertTo-Json -Depth 5 | Set-Content $Path
    }
    function Invoke-Undo {
        Remove-Item "$sb\actions.txt" -ErrorAction SilentlyContinue
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$sb\scripts\Restore.ps1" 2>&1 | Out-String
        [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out; Actions = @(Get-Content "$sb\actions.txt" -ErrorAction SilentlyContinue) }
    }
    # a) normal Undo with the backup on the PC, PC already renamed (name differs from backup)
    New-UndoBackup "$sb\state\backup.json" 'SER1' 5
    $u = Invoke-Undo
    Check 'undo run: exit code 0' ($u.Code -eq 0) $u.Out
    Check 'undo run: registry value put back' ((Get-Raw $regPath 'V').Value -eq 5)
    Check 'undo run: PC name put back' ($u.Actions -contains 'rename DESKTOP-1') ($u.Actions -join '; ')
    Check 'undo run: firewall put back to off' ($u.Actions -contains 'firewall off') ($u.Actions -join '; ')
    Check 'undo run: used backup renamed' (-not (Test-Path "$sb\state\backup.json") -and @(Get-ChildItem "$sb\state\backup-undone-*.json").Count -eq 1)
    # b) backup on the PC lost: copy on the stick under the OLD PC name is found by serial; a clone's copy is not used
    New-UndoBackup "$sbLogs\DESKTOP-1_SER1_backup.json" 'SER1' 6
    New-UndoBackup "$sbLogs\DESKTOP-1_SER2_backup.json" 'SER2' 7
    (Get-Item "$sbLogs\DESKTOP-1_SER2_backup.json").LastWriteTime = (Get-Date).AddMinutes(5)
    Set-ItemProperty -Path $regPath -Name 'V' -Value 99
    $u = Invoke-Undo
    Check 'undo from stick copy: exit code 0' ($u.Code -eq 0) $u.Out
    Check 'undo from stick copy: own values used, not the clone''s' ((Get-Raw $regPath 'V').Value -eq 6)
    Check 'undo from stick copy: own copy renamed, clone copy untouched' (-not (Test-Path "$sbLogs\DESKTOP-1_SER1_backup.json") -and (Test-Path "$sbLogs\DESKTOP-1_SER2_backup.json"))
    # c) only another PC's copy (and an old-style copy) on the stick: nothing changed
    New-UndoBackup "$sbLogs\$($env:COMPUTERNAME)_backup.json" $null 8
    Set-ItemProperty -Path $regPath -Name 'V' -Value 99
    $u = Invoke-Undo
    Check 'undo refuses other PCs'' copies (exit 1, nothing changed)' ($u.Code -eq 1 -and (Get-Raw $regPath 'V').Value -eq 99 -and -not $u.Actions) $u.Out

    # ------------------------------------------------------------ 6. read-only system info
    $w = Get-WindowsInfo
    Check "Windows info ($($w.EditionID), build $($w.Build), Home=$($w.IsHome))" ($w.EditionID -and $w.Build -gt 0)
    Check 'Cambodia time zone ID exists' ($null -ne [TimeZoneInfo]::FindSystemTimeZoneById('SE Asia Standard Time'))
    # Fallbacks for PCs with damaged WMI ("Invalid namespace" in the field logs)
    $dk = Get-SystemDiskInfo -NoStorageWmi
    Check "disk info without Storage WMI ($($dk.Model), $($dk.SizeGB) GB, free $($dk.FreeGB) GB)" ($dk.Model -ne 'Unknown' -and $dk.SizeGB -gt 0 -and $dk.FreeGB -gt 0 -and $dk.Source -eq 'cimv2')
    $dk2 = Get-SystemDiskInfo
    Check "disk info normal ($($dk2.Type) $($dk2.Model))" ($dk2.Model -ne 'Unknown' -and $dk2.FreeGB -gt 0)
    $dt = Get-DefragTask
    Check "defrag task readable without WMI (enabled=$($dt.Enabled))" ($dt.Enabled -is [bool])
    Check 'WMI probe: missing namespace detected' (-not (Test-WmiClass 'root/Microsoft/Windows/NoSuchThing' 'X'))
    Check 'WMI probe: classic WMI works' (Test-WmiClass 'root/cimv2' 'Win32_OperatingSystem')
    $admins = @(Get-AdminProfiles)
    Check "admin accounts readable ($($admins -join ', '))" ($admins -is [array] -and -not ($admins | Where-Object { $_ -eq 'Administrator' }))
    Check 'Private firewall state readable' (@(0, 1) -contains (Get-PrivateFirewallState))
    Check 'pending PC name readable' ((Get-PendingComputerName) -ne '')
    if ([Console]::IsInputRedirected) { Check 'name prompt never waits without a keyboard' ($null -eq (Read-LineWithTimeout 'x' 5)) }
    Check 'Cambodia time zone is UTC+7, no daylight saving' (([TimeZoneInfo]::FindSystemTimeZoneById('SE Asia Standard Time').BaseUtcOffset.TotalHours -eq 7) -and -not [TimeZoneInfo]::FindSystemTimeZoneById('SE Asia Standard Time').SupportsDaylightSavingTime)
}
catch {
    $script:Fail++
    Write-Host "FAIL  unexpected error: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)" -ForegroundColor Red
}
finally {
    if (Test-Path $regPath) { Remove-Item $regPath -Recurse -Force }
    if (Test-Path "$work\temp\link") { cmd /c rmdir "$work\temp\link" | Out-Null }   # remove junction only, not its target
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "$script:Pass passed, $script:Fail failed" -ForegroundColor $(if ($script:Fail) { 'Red' } else { 'Green' })
if ($script:Fail) { exit 1 } else { exit 0 }
