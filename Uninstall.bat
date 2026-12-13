@echo off
rem Claude VPN Guard - remove everything. Double-click this file.
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell.exe -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
set "U=%ProgramFiles%\ClaudeVpnGuard\uninstall.ps1"
if not exist "%U%" set "U=%~dp0app\uninstall.ps1"
start "" conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%U%"