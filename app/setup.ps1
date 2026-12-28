# Claude VPN Guard - installs (or updates) everything. Needs Administrator.
# Normally started by Install.bat -> installer.ps1 (the install window). Can also be used directly:
#   setup.ps1 -AllowedIP 1.2.3.4            -> install with this allowed exit IP (several: "1.2.3.4, 5.6.7.8")
#   setup.ps1 -AllowedIP 1.2.3.4 -EnableLogging   -> also turn on firewall + Windows audit logging (for tests)
#   setup.ps1 -AllowedIP 1.2.3.4 -Language en     -> shield, messages and report in English (fa = Persian, the default)
# Output lines start with STEP: / OK: / WARN: / ERROR: so the install window can show progress.
param(
    [Parameter(Mandatory = $true)][string]$AllowedIP,
    [switch]$EnableLogging,
    [ValidateSet('', 'fa', 'en')][string]$Language = '',
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'ClaudeVpnGuard')
)
$ErrorActionPreference = 'Stop'
$Version = '1.4.0'
$src     = $PSScriptRoot
$dataDir = Join-Path $env:ProgramData 'ClaudeVpnGuard'
$files   = 'guard.ps1', 'watchdog.ps1', 'tray-icon.ps1', 'launch-claude.ps1', 'setup.ps1', 'uninstall.ps1', 'installer.ps1'
function Out-Line($m) { [Console]::Out.WriteLine($m); [Console]::Out.Flush() }

try {
    # ---------- 0) checks ----------
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { Out-Line 'ERROR:not-admin'; exit 1 }
    foreach ($f in 'guard.ps1', 'watchdog.ps1', 'tray-icon.ps1', 'launch-claude.ps1', 'uninstall.ps1') {
        if (-not (Test-Path (Join-Path $src $f))) { Out-Line "ERROR:missing $f"; exit 1 }
    }
    $list = @($AllowedIP -split '[,;\s]+' | Where-Object { $_ })
    foreach ($x in $list) {
        $ip = $null
        if (-not [System.Net.IPAddress]::TryParse($x, [ref]$ip) -or $x -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { Out-Line "ERROR:bad-ip $x"; exit 1 }
    }
    if ($list.Count -eq 0) { Out-Line 'ERROR:no-ip'; exit 1 }

    # The signed-in user (the guard and the tray icon run as this user, even if an admin account approved UAC)
    $user = (Get-CimInstance Win32_ComputerSystem).UserName
    if (-not $user) { $user = "$env:USERDOMAIN\$env:USERNAME" }
    $sid = (New-Object System.Security.Principal.NTAccount($user)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    $profilePath = (Get-CimInstance Win32_UserProfile | Where-Object SID -eq $sid).LocalPath
    $desktop = if ($profilePath -and (Test-Path "$profilePath\Desktop")) { "$profilePath\Desktop" } else { [Environment]::GetFolderPath('Desktop') }

    # ---------- 1) stop an older version ----------
    Out-Line 'STEP:stop'
    foreach ($tn in 'ClaudeVpnGuardWatchdog', 'ClaudeVpnGuard', 'ClaudeVpnGuardTray') { Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { ($_.CommandLine -like '*guard.ps1*' -or $_.CommandLine -like '*watchdog.ps1*' -or $_.CommandLine -like '*tray-icon.ps1*') -and $_.ProcessId -ne $PID -and $_.CommandLine -notlike '*installer.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 500

    # ---------- 2) copy the program (admin-only folder) ----------
    Out-Line 'STEP:copy'
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    $srcFull = (Resolve-Path $src).Path.TrimEnd('\'); $dstFull = (Resolve-Path $InstallDir).Path.TrimEnd('\')
    if ($srcFull -ne $dstFull) {
        foreach ($f in $files) { $p = Join-Path $src $f; if (Test-Path $p) { Copy-Item $p (Join-Path $InstallDir $f) -Force } }
        $root = Split-Path $src -Parent
        foreach ($f in 'README.md', 'README.fa.md', 'LICENSE') { $p = Join-Path $root $f; if (Test-Path $p) { Copy-Item $p (Join-Path $InstallDir $f) -Force } }
        Remove-Item (Join-Path $InstallDir 'README.en.md') -Force -ErrorAction SilentlyContinue   # up to 1.3.2 the English guide had this name (now README.md)
    }
    Get-ChildItem $InstallDir -File | Unblock-File -ErrorAction SilentlyContinue

    # ---------- 3) data folder (reports + the tray's flags), files inside writable by the tray icon ----------
    # Users may change files INSIDE it, but not delete or rename the folder. The settings that decide what is
    # allowed go to its "config" subfolder, which is admin-only (guard.ps1 sets that up: Protect-ConfigDir).
    Out-Line 'STEP:data'
    New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    & icacls.exe $dataDir /remove:g '*S-1-5-32-545' | Out-Null
    & icacls.exe $dataDir /grant '*S-1-5-32-545:(OI)(CI)(IO)M' | Out-Null   # Users: modify the files inside only
    if ($Language) { [System.IO.File]::WriteAllText((Join-Path $dataDir 'language.txt'), $Language) }   # empty = keep the earlier choice
    $guard = Join-Path $InstallDir 'guard.ps1'

    # ---------- 4) allowed exit IP(s) ----------
    Out-Line 'STEP:ip'
    $now = @(); try { $now = @([System.IO.File]::ReadAllLines((Join-Path $dataDir 'config\allowed-exit-ips.txt')) | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) } catch { }
    if (($now -join ',') -ne ($list -join ',')) {   # an update with the same IP is not a change
        $r = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $guard -SetIP ($list -join ',')
        if ($LASTEXITCODE -ne 0) { Out-Line "ERROR:setip $r"; exit 1 }
    }

    # ---------- 5) firewall + DNS rules ----------
    Out-Line 'STEP:firewall'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $guard -FirewallOnce | Out-Null
    $nRules = @(Get-NetFirewallRule -DisplayName 'ClaudeVpnGuard-Block*' -ErrorAction SilentlyContinue).Count
    if ($nRules -eq 0) { Out-Line 'WARN:no-firewall-rules' }
    if ($EnableLogging) {
        & icacls.exe $dataDir /grant 'NT SERVICE\mpssvc:(OI)(CI)M' | Out-Null
        Set-NetFirewallProfile -Profile Domain,Private,Public -LogBlocked True -LogAllowed True -LogFileName (Join-Path $dataDir 'pfirewall.log') -LogMaxSizeKilobytes 32767
        auditpol /set /subcategory:"{0CCE9226-69AE-11D9-BED3-505054503030}" /success:disable /failure:enable | Out-Null
        auditpol /set /subcategory:"{0CCE9225-69AE-11D9-BED3-505054503030}" /failure:enable | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dataDir 'logging-enabled.flag'), '')
    }

    # ---------- 6) start at logon: the guard (elevated) and the tray icon (normal user) ----------
    Out-Line 'STEP:tasks'
    $trig = New-ScheduledTaskTrigger -AtLogOn -User $user
    # "conhost.exe --headless" runs PowerShell with no window at all. Plain "powershell -WindowStyle Hidden" still shows
    # an empty window when Windows Terminal is the default terminal (Windows 11), and closing that window would end the program.
    $a  = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$guard`""
    $pr = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $s  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName 'ClaudeVpnGuard' -Action $a -Trigger $trig -Principal $pr -Settings $s -Description 'Claude VPN Guard: Claude only through the allowed VPN exit IP' -Force | Out-Null
    $tray = Join-Path $InstallDir 'tray-icon.ps1'
    $ta = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tray`""
    $tp = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    # restart the tray icon if Windows ends it by mistake (closing it from its menu exits normally and is not restarted)
    $ts = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    # watchdog: SYSTEM, from Windows start. If the guard stops answering, it blocks Claude everywhere (fail closed).
    $wd = Join-Path $InstallDir 'watchdog.ps1'
    $wa = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$wd`""
    $wp = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $ws = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName 'ClaudeVpnGuardWatchdog' -Action $wa -Trigger (New-ScheduledTaskTrigger -AtStartup) -Principal $wp -Settings $ws -Description 'Claude VPN Guard: blocks Claude if the guard stops answering' -Force | Out-Null
    Register-ScheduledTask -TaskName 'ClaudeVpnGuardTray' -Action $ta -Trigger $trig -Principal $tp -Settings $ts -Description 'Claude VPN Guard: status icon next to the clock' -Force | Out-Null

    # Start the guard right away, so the time without one stays short. It starts blocked; -Handover verifies the IP
    # first, so an update does not close Claude when the VPN is on the right server.
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $guard -Handover | Out-Null
    Start-ScheduledTask -TaskName 'ClaudeVpnGuard'

    # ---------- 7) shortcuts (desktop + Start menu) ----------
    Out-Line 'STEP:shortcuts'
    $sh = New-Object -ComObject WScript.Shell
    $claudeIcon = @(
        (Get-AppxPackage -Name 'Claude' -AllUsers -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.InstallLocation 'app\Claude.exe' }),
        "$profilePath\AppData\Local\AnthropicClaude\claude.exe",
        "$profilePath\AppData\Local\Programs\Claude\Claude.exe"
    ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $claudeIcon) { $claudeIcon = "$env:SystemRoot\System32\imageres.dll,101" }
    $shield = "$env:SystemRoot\System32\imageres.dll,101"
    function New-Shortcut($path, $script, $icon, $desc, [switch]$Sta) {
        $l = $sh.CreateShortcut($path)
        $l.TargetPath = "$env:SystemRoot\System32\conhost.exe"   # no window, see the note at the tasks above
        $staArg = if ($Sta) { '-STA ' } else { '' }
        $l.Arguments = "--headless powershell.exe -NoProfile $staArg-ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
        $l.WindowStyle = 7; $l.Description = $desc
        if ($icon) { $l.IconLocation = $icon }
        $l.Save()
    }
    $launcher = Join-Path $InstallDir 'launch-claude.ps1'
    New-Shortcut (Join-Path $desktop 'Claude (VPN).lnk') $launcher $claudeIcon 'Open Claude only if the VPN exit IP is the allowed one'
    New-Shortcut (Join-Path $desktop 'Claude VPN Guard.lnk') (Join-Path $InstallDir 'tray-icon.ps1') "$env:SystemRoot\System32\imageres.dll,101" 'Claude VPN Guard: shield next to the clock (opens the report if it is already running)' -Sta
    $menu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Claude VPN Guard'
    New-Item -ItemType Directory -Path $menu -Force | Out-Null
    New-Shortcut (Join-Path $menu 'Claude (VPN).lnk') $launcher $claudeIcon 'Open Claude only if the VPN exit IP is the allowed one'
    New-Shortcut (Join-Path $menu 'Claude VPN Guard.lnk') $tray $shield 'Status icon next to the clock (opens the report if it is already running)' -Sta
    $u = $sh.CreateShortcut((Join-Path $menu 'Uninstall Claude VPN Guard.lnk'))
    $u.TargetPath = "$env:SystemRoot\System32\conhost.exe"; $u.Arguments = "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$InstallDir\uninstall.ps1`""
    $u.IconLocation = "$env:SystemRoot\System32\imageres.dll,84"; $u.WindowStyle = 7; $u.Save()
    foreach ($g in @(@('README.fa.md', 'Guide (فارسی).lnk'), @('README.md', 'Guide (English).lnk'))) {
        $p = Join-Path $InstallDir $g[0]
        if (Test-Path $p) { $l = $sh.CreateShortcut((Join-Path $menu $g[1])); $l.TargetPath = 'notepad.exe'; $l.Arguments = "`"$p`""; $l.Save() }
    }

    # ---------- 8) "Installed apps" entry (Settings > Apps) ----------
    Out-Line 'STEP:register'
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ClaudeVpnGuard'
    New-Item -Path $k -Force | Out-Null
    $vals = @{
        DisplayName = 'Claude VPN Guard'; DisplayVersion = $Version; Publisher = 'Claude VPN Guard (unofficial, open source)'
        InstallLocation = $InstallDir; DisplayIcon = "$env:SystemRoot\System32\imageres.dll,101"
        UninstallString = "conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$InstallDir\uninstall.ps1`""
        QuietUninstallString = "conhost.exe --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$InstallDir\uninstall.ps1`" -Quiet"
    }
    foreach ($n in $vals.Keys) { Set-ItemProperty -Path $k -Name $n -Value $vals[$n] }
    Set-ItemProperty -Path $k -Name NoModify -Value 1 -Type DWord; Set-ItemProperty -Path $k -Name NoRepair -Value 1 -Type DWord
    [System.IO.File]::WriteAllText((Join-Path $dataDir 'version.txt'), $Version)

    # ---------- 9) start now ----------
    Out-Line 'STEP:start'
    # the tray icon sometimes does not start right after an old copy was stopped -> check and retry
    for ($try = 0; $try -lt 4; $try++) {
        Start-Sleep -Seconds 2
        Start-ScheduledTask -TaskName 'ClaudeVpnGuardTray' -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 4
        $trayUp = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*tray-icon.ps1*' }
        if ($trayUp) { break }
    }
    if (-not $trayUp) { Out-Line 'WARN:guard-slow' }
    $statusFile = Join-Path $dataDir 'status.json'
    for ($i = 0; $i -lt 30 -and -not (Test-Path $statusFile); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not (Test-Path $statusFile)) { Out-Line 'WARN:guard-slow' }
    Start-ScheduledTask -TaskName 'ClaudeVpnGuardWatchdog' -ErrorAction SilentlyContinue   # after the guard is up
    Out-Line "OK:done $Version"
    exit 0
} catch {
    Out-Line "ERROR:exception $($_.Exception.Message)"
    exit 1
}
