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

    # ------------------------------------------------------------ 5b. lessons from the first lab test
    Check 'PC id: Dell service tag'      ((Select-PcId 'abc1234' '' '') -eq 'ABC1234')
    Check 'PC id: junk serial -> UUID'   ((Select-PcId 'To be filled by O.E.M.' '4C4C4544-0035-4A10-8052-B4C04F4D3532' '') -eq 'U4C4C454400354A108052B4C04F4D3532')
    Check 'PC id: junk UUID -> MAC'      ((Select-PcId 'Default string' '03000200-0400-0500-0006-000700080009' 'A4:BB:6D:01:02:03') -eq 'MA4BB6D010203')
    Check 'PC id: all junk -> empty'     ((Select-PcId '00000000' 'FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF' '') -eq '')
    Check 'support end 23H2 Pro'         ((Get-SupportEnd 22631 'Professional') -eq [datetime]'2025-11-11')
    Check 'support end unknown: Education / new build' ($null -eq (Get-SupportEnd 22631 'Education') -and $null -eq (Get-SupportEnd 99999 'Core'))
    Check 'Firefox pattern: site'        ((ConvertTo-FirefoxPattern 'youtube.com') -eq '*://*.youtube.com/*')
    Check 'Firefox pattern: path'        ((ConvertTo-FirefoxPattern 'mozilla.org/firefox') -eq '*://*.mozilla.org/firefox*')
    $rows = @([pscustomobject]@{ Computer = 'PC'; PcId = 'A1'; MachineSid = 'S1' }, [pscustomobject]@{ Computer = 'PC'; PcId = 'B2'; MachineSid = 'S2' })
    Check 'clone warning: same name only'  (@(Get-CloneWarnings $rows 'A1' 'PC' 'S1').Count -eq 1)
    Check 'clone warning: none for unique' (@(Get-CloneWarnings $rows 'A1' 'PC-01' 'S1').Count -eq 0)
    Check 'firewall state read (3 profiles)' (@(Get-FirewallState).Count -eq 3)
    Check 'defrag task read without WMI'   ((Get-DefragTask).Enabled -is [bool])
    Check 'firewall rule: unknown = null'  ($null -eq (Test-FirewallRuleOn 'No-Such-Rule'))
    Set-Content "$work\own.json" '{}'
    $threw = $false; try { Assert-TrustedOwner "$work\own.json" } catch { $threw = $true }
    Check 'own backup file is trusted' (-not $threw)
    $threw = $false; try { Assert-TrustedOwner "$env:SystemRoot\explorer.exe" } catch { $threw = $true }
    Check 'file of another owner is refused' $threw
    # same code as on the PC, but with this user instead of Administrators (no admin rights needed)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Protect-Folder "$work\locked" "O:${me}D:PAI(A;OICI;FA;;;$me)"
    $acl = [IO.Directory]::GetAccessControl("$work\locked")
    Check 'protected folder: no inherited or extra rights' ($acl.AreAccessRulesProtected -and $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]).Count -eq 1)
    $null = cmd /c mklink /J "$work\fakestate" "$work\locked" 2>&1
    $threw = $false; try { Protect-Folder "$work\fakestate" "O:${me}D:PAI(A;OICI;FA;;;$me)" } catch { $threw = $true }
    cmd /c rmdir "$work\fakestate" | Out-Null
    Check 'protected folder: junction refused' $threw

    # ------------------------------------------------------------ 6. read-only system info
    $w = Get-WindowsInfo
    Check "Windows info ($($w.EditionID), build $($w.Build), Home=$($w.IsHome))" ($w.EditionID -and $w.Build -gt 0)
    Check 'Cambodia time zone ID exists' ($null -ne [TimeZoneInfo]::FindSystemTimeZoneById('SE Asia Standard Time'))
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
