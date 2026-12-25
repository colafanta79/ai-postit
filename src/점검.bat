@echo off
rem AI Post-it self check. ASCII only.
cd /d "%~dp0"
if exist "%~dp0diagnose.ps1" (powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0diagnose.ps1") else (powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\TeamPostIt\diagnose.ps1")
echo.
pause
