@echo off
setlocal
title School PC Optimization - OPTIMIZE
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
rem Started from a 32-bit program? Then use the 64-bit PowerShell (32-bit cannot see all settings).
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"

rem "fltmc" only works as administrator (more reliable than "net session").
fltmc >nul 2>&1
if errorlevel 1 (
    if /i "%~1"=="/elevated" (
        echo ERROR: could not get administrator rights. Use an administrator account.
        pause
        exit /b 1
    )
    echo Asking for administrator permission...
    set "SELF=%~f0"
    "%PS%" -NoProfile -Command "try { Start-Process -FilePath $env:SELF -ArgumentList '/elevated' -Verb RunAs -ErrorAction Stop } catch { Write-Host 'Cancelled: administrator permission is needed.' -ForegroundColor Red; Start-Sleep 5 }"
    exit /b
)

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Optimize.ps1"
set "RC=%errorlevel%"
echo.
if "%RC%"=="0" (echo Finished OK. Please RESTART this PC.) else (echo Finished with problems [code %RC%]. Read the red and yellow lines above.)
pause
exit /b %RC%