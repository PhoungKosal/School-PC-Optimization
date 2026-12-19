<#
  Undo everything Optimize.ps1 changed on this PC, using the backup it saved in
  C:\ProgramData\SchoolPCOptimize\backup.json. Start it with 2-UNDO.bat.
#>

. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
Initialize-Log 'undo'
Write-Log "=== Undoing optimization on $env:COMPUTERNAME ==="

if (-not (Test-Path $BackupFile)) {
    Write-Log 'No backup found on this PC - it was never optimized, nothing to undo.' WARN
    exit 1
}
Read-Backup

$hives = @()
if ($script:State.Registry | Where-Object { $_.Scope -like 'USER:*' }) { $hives = @(Mount-UserHives) }

try {
    foreach ($e in $script:State.Registry) {
        try {
            if ($e.Scope -eq 'HKLM') {
                $root = 'HKLM:'
            } else {
                $id = $e.Scope.Substring(5)
                $h  = $hives | Where-Object { $_.Id -eq $id } | Select-Object -First 1
                if (-not $h) { Write-Log "  profile $id no longer exists - skipped $($e.Name)" WARN; continue }
                $root = $h.Root
            }
            $path = "$root\$($e.Key)"
            if ($e.Existed) {
                $v = $e.Value
                switch ($e.Type) {
                    'Binary'      { $v = [byte[]]@($v) }
                    'MultiString' { $v = [string[]]@($v) }
                }
                if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
                New-ItemProperty -Path $path -Name $e.Name -Value $v -PropertyType $e.Type -Force -ErrorAction Stop | Out-Null
                Write-Log "  put back: $($e.Key)\$($e.Name)"
            } elseif (Test-Path $path) {
                Remove-ItemProperty -Path $path -Name $e.Name -ErrorAction SilentlyContinue
                Write-Log "  removed:  $($e.Key)\$($e.Name)"
            }
        } catch {
            Write-Log "  FAILED $($e.Key)\$($e.Name): $($_.Exception.Message)" ERROR
            $script:Failures++
        }
    }
} finally {
    Dismount-UserHives $hives
}

if ($script:State.PowerScheme) {
    $null = powercfg /setactive $script:State.PowerScheme 2>$null
    if ($LASTEXITCODE -eq 0) { Write-Log '  power plan put back' } else { Write-Log '  could not put back power plan' WARN }
}

if ($script:Failures -eq 0) {
    # Keep the old backup under a new name; a future Optimize run will take a fresh one.
    Rename-Item $BackupFile ('backup-undone-{0:yyyyMMdd-HHmm}.json' -f (Get-Date))
    Write-Log '=== Undo finished. RESTART this PC. ===' OK
} else {
    Write-Log "=== Undo finished with $($script:Failures) error(s). Backup kept so you can try again. Restart this PC. ===" WARN
}
Write-Log "Log: $script:LogFile"
