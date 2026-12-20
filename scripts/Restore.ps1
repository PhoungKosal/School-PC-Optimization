<#
  Undo everything Optimize.ps1 changed on this PC. Start it with 2-UNDO.bat.
  Uses C:\ProgramData\SchoolPCOptimize\backup.json, or the copy on the USB stick
  (logs\<PC name>_<serial>_backup.json) if the one on the PC is missing or damaged.
#>

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
$protectError = $null
try { Protect-Folder $StateDir } catch { $protectError = $_.Exception.Message }
Initialize-Log 'undo'
Write-Log "=== Undoing optimization on $env:COMPUTERNAME (serial $(Get-PcId)) ==="
if ($protectError) { Write-Log "Could not protect $StateDir from changes by students: $protectError" WARN }

# The backup on the PC always belongs to this Windows (even if the PC was renamed or cloned since).
# The USB copy is used only if its hardware ID is this PC: names are not unique on cloned PCs.
$kitCopy = Find-KitBackup
$loaded  = $null
foreach ($candidate in @($BackupFile, $kitCopy)) {
    if (-not $candidate -or -not (Test-Path -LiteralPath $candidate)) { continue }
    try {
        if ($candidate -eq $BackupFile) { Assert-TrustedOwner $candidate }
        Read-Backup $candidate; $loaded = $candidate; break
    } catch { Write-Log "Backup $candidate cannot be used: $($_.Exception.Message)" WARN }
}
if (-not $loaded) {
    Write-Log 'No usable backup found - this PC was never optimized (or the backup was deleted). Nothing changed.' WARN
    $null = Copy-ToKit $script:LogFile
    exit 1
}
Write-Log "Using backup: $loaded (made $($script:State.Created))"

$hives = @()
if ($script:State.Registry | Where-Object { $_.Scope -like 'USER:*' }) { $hives = @(Mount-UserHives) }
try {
    Restore-Registry $hives
} finally {
    Dismount-UserHives $hives
}

if ($script:State.PowerScheme) {
    $null = powercfg /setactive $script:State.PowerScheme 2>&1
    if ($LASTEXITCODE -eq 0) { Write-Log '  power plan put back' }
    else { Write-Log '  could not put back the power plan - choose it in Control Panel > Power Options' WARN }
}
if ($script:State.CreatedPowerScheme -and $script:State.CreatedPowerScheme -ne $script:State.PowerScheme) {
    $null = powercfg /delete $script:State.CreatedPowerScheme 2>&1
}

if ($script:State.DefragWasOff) {
    try { (Get-DefragTask).Enabled = $false; Write-Log '  weekly defrag turned off again (as it was)' }
    catch { Write-Log "  could not put back the defrag task: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

if ($script:State.TimeZone -and (Get-TimeZone).Id -ne $script:State.TimeZone) {
    try { Set-TimeZone -Id $script:State.TimeZone -ErrorAction Stop; Write-Log "  time zone put back: $($script:State.TimeZone)" }
    catch { Write-Log "  could not put back time zone: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

if ($script:Failures -eq 0) {
    # Keep the used backup under a new name; the next Optimize run makes a fresh one.
    $stamp = '{0:yyyyMMdd-HHmmss}' -f (Get-Date)
    if (Test-Path $BackupFile) { Rename-Item $BackupFile "backup-undone-$stamp.json" }
    if ($kitCopy) { try { Rename-Item -LiteralPath $kitCopy "$(Get-PcLabel)_backup-undone-$stamp.json" -ErrorAction Stop } catch { } }
    Write-Log '=== Undo finished. RESTART this PC. ===' OK
} else {
    Write-Log "=== Undo finished with $($script:Failures) error(s). The backup is kept, so you can run Undo again. RESTART this PC. ===" ERROR
}
Write-Log "Log on this PC: $script:LogFile"
$null = Copy-ToKit $script:LogFile
if ($script:Failures -gt 0) { exit 1 }
exit 0
