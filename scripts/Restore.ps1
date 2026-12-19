<#
  Undo everything Optimize.ps1 changed on this PC. Start it with 2-UNDO.bat.
  Uses C:\ProgramData\SchoolPCOptimize\backup.json, or the copy on the USB stick
  (logs\<PC name>_backup.json) if the one on the PC is missing or damaged.
#>

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
Initialize-Log 'undo'
Write-Log "=== Undoing optimization on $env:COMPUTERNAME ==="

$kitCopy = Join-Path $KitLogDir "$($env:COMPUTERNAME)_backup.json"
$loaded  = $null
foreach ($candidate in @($BackupFile, $kitCopy)) {
    if (-not (Test-Path $candidate)) { continue }
    try { Read-Backup $candidate; $loaded = $candidate; break }
    catch { Write-Log "Backup $candidate is damaged: $($_.Exception.Message)" WARN }
}
if (-not $loaded) {
    Write-Log 'No usable backup found - this PC was never optimized (or the backup was deleted). Nothing changed.' WARN
    $null = Copy-ToKit $script:LogFile
    exit 1
}
if ($script:State.Computer -and $script:State.Computer -ne $env:COMPUTERNAME) {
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

if ($script:Failures -eq 0) {
    # Keep the used backup under a new name; the next Optimize run makes a fresh one.
    $stamp = '{0:yyyyMMdd-HHmmss}' -f (Get-Date)
    if (Test-Path $BackupFile) { Rename-Item $BackupFile "backup-undone-$stamp.json" }
    if (Test-Path $kitCopy) { try { Rename-Item $kitCopy "$($env:COMPUTERNAME)_backup-undone-$stamp.json" -ErrorAction Stop } catch { } }
    Write-Log '=== Undo finished. RESTART this PC. ===' OK
} else {
    Write-Log "=== Undo finished with $($script:Failures) error(s). The backup is kept, so you can run Undo again. RESTART this PC. ===" ERROR
}
Write-Log "Log on this PC: $script:LogFile"
$null = Copy-ToKit $script:LogFile
if ($script:Failures -gt 0) { exit 1 }
exit 0
