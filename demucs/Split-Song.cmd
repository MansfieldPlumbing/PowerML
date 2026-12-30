@echo off
rem Drop songs on this file, or double-click it. It only starts Split-Song.ps1, which sits beside it.
where pwsh >nul 2>nul
if errorlevel 1 (
    echo This needs PowerShell 7, which is free from Microsoft. To get it, run this in a terminal and then try again:
    echo.
    echo     winget install Microsoft.PowerShell
    echo.
    pause
    exit /b 1
)
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0Split-Song.ps1" %*
echo.
pause
