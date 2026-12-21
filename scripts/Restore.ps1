<#
  Undo everything Optimize.ps1 changed on this PC. Start it with 2-UNDO.bat.
  Uses C:\ProgramData\SchoolPCOptimize\backup.json, or the copy on the USB stick
  (logs\<PC name>_<serial>_backup.json) if the one on the PC is missing or damaged.
  Also puts back the PC name and the Private firewall profile if Optimize changed them.
#>

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
$hwId = Get-HardwareId
Initialize-Log 'undo' (Get-KitPrefix $hwId)
Write-Log "=== Undoing optimization on $env:COMPUTERNAME (hardware ID $hwId) ==="

# Copies on the stick for THIS hardware, newest first. After a rename the copy still carries the
# OLD PC name, so search by serial number, not by the current name.
$kitCopies = @()
if (Test-Path $KitLogDir) {
    $kitCopies = @(Get-ChildItem -Path $KitLogDir -Filter "*_$($hwId)_backup.json" -ErrorAction SilentlyContinue |
                   Sort-Object LastWriteTime -Descending | ForEach-Object { $_.FullName })
}
$oldCopy = Join-Path $KitLogDir "$($env:COMPUTERNAME)_backup.json"   # name used by older kit versions
$loaded  = $null
foreach ($candidate in @($BackupFile) + $kitCopies + @($oldCopy)) {
    if (-not (Test-Path $candidate)) { continue }
    try { Read-Backup $candidate } catch { Write-Log "Backup $candidate is damaged: $($_.Exception.Message)" WARN; continue }
    if ($candidate -ne $BackupFile -and $script:State.HardwareId -ne $hwId) {
        # Copies on the USB stick are only trusted if they were made on THIS hardware: cloned PCs
        # share the same name, and another PC's original values must never be put on this one.
        if ($script:State.HardwareId) { Write-Log "Skipped $candidate - it was made on other hardware ($($script:State.HardwareId), this PC is $hwId)." WARN }
        else { Write-Log "Skipped $candidate - made by an older kit version that cannot tell PCs with the same name apart. If you are SURE it is from this PC, copy it to $BackupFile and run Undo again." WARN }
        continue
    }
    if ($candidate -eq $BackupFile -and $script:State.HardwareId -and $script:State.HardwareId -ne $hwId) {
        Write-Log "The backup on this PC was made on other hardware ($($script:State.HardwareId)): the disk was probably cloned after optimizing. Using it." WARN
    }
    $loaded = $candidate; break
}
if (-not $loaded) {
    Write-Log 'No usable backup found - this PC was never optimized (or the backup was deleted). Nothing changed.' WARN
    $null = Copy-ToKit $script:LogFile
    exit 1
}
if (-not (Test-BackupBelongsHere $script:State $env:COMPUTERNAME $hwId)) {
    Write-Log "This backup belongs to PC '$($script:State.Computer)', not $env:COMPUTERNAME. Nothing changed." ERROR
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

if ($script:State.TimeZone -and (Get-TimeZone).Id -ne $script:State.TimeZone) {
    try { Set-TimeZone -Id $script:State.TimeZone -ErrorAction Stop; Write-Log "  time zone put back: $($script:State.TimeZone)" }
    catch { Write-Log "  could not put back time zone: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

# Private firewall profile: only turned off again if it WAS off before Optimize turned it on.
if ($null -ne $script:State.FirewallPrivateOriginal -and [int]$script:State.FirewallPrivateOriginal -eq 0 -and (Get-PrivateFirewallState) -ne 0) {
    try { Set-PrivateFirewallState 'off'; Write-Log "  Private firewall profile put back: off" }
    catch { Write-Log "  could not put back the Private firewall profile: $($_.Exception.Message)" ERROR; $script:Failures++ }
}

# PC name: put back the name it had before Optimize renamed it.
switch (Get-RenameBackAction $script:State.OriginalComputerName $script:State.RenamedTo (Get-PendingComputerName)) {
    'rename' {
        try { Set-PcName $script:State.OriginalComputerName; Write-Log "  PC name put back: $($script:State.OriginalComputerName) (after restart)" }
        catch { Write-Log "  could not put back the PC name '$($script:State.OriginalComputerName)': $($_.Exception.Message)" ERROR; $script:Failures++ }
    }
    'changed' { Write-Log "  PC name not changed back: it was renamed again after Optimize (now '$(Get-PendingComputerName)', original '$($script:State.OriginalComputerName)')." WARN }
}

if ($script:Failures -eq 0) {
    # Keep the used backup under a new name; the next Optimize run makes a fresh one.
    $stamp = '{0:yyyyMMdd-HHmmss}' -f (Get-Date)
    if (Test-Path $BackupFile) { Rename-Item $BackupFile "backup-undone-$stamp.json" }
    # Rename only THIS PC's copy on the stick (never the old-style shared name: it may belong to a clone).
    foreach ($c in $kitCopies) { try { Rename-Item $c ((Split-Path $c -Leaf) -replace '_backup\.json$', "_backup-undone-$stamp.json") -ErrorAction Stop } catch { } }
    Write-Log '=== Undo finished. RESTART this PC. ===' OK
} else {
    Write-Log "=== Undo finished with $($script:Failures) error(s). The backup is kept, so you can run Undo again. RESTART this PC. ===" ERROR
}
Write-Log "Log on this PC: $script:LogFile"
$null = Copy-ToKit $script:LogFile
if ($script:Failures -gt 0) { exit 1 }
exit 0
