@echo off
rem Claude VPN Guard - installer. Double-click this file.
cd /d "%~dp0"
if not exist "%~dp0app\installer.ps1" (
  echo.
  echo  Please EXTRACT the whole ZIP file first ^(right-click the ZIP ^> Extract All^),
  echo  then double-click Install.bat inside the extracted folder.
  echo.
  pause
  exit /b 1
)
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell.exe -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0app' -File | Unblock-File" >nul 2>&1
start "" conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0app\installer.ps1"