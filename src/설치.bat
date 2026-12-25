@echo off
rem AI Post-it installer. ASCII only so Korean Windows (CP949) never garbles it.
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
echo.
pause
