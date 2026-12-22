# Claude VPN Guard - remove everything. Needs Administrator (Uninstall.bat asks for it).
#   uninstall.ps1          -> asks "are you sure?" (Persian + English), then removes everything
#   uninstall.ps1 -Quiet   -> no questions
param([switch]$Quiet)
Add-Type -AssemblyName System.Windows.Forms
$title = 'Claude VPN Guard'
# language chosen for the shield (read now, the data folder is deleted below)
$fa = $true; try { $fa = ([IO.File]::ReadAllText((Join-Path $env:ProgramData 'ClaudeVpnGuard\language.txt'))).Trim() -ne 'en' } catch { }
$rtl = if ($fa) { [Windows.Forms.MessageBoxOptions]::RtlReading -bor [Windows.Forms.MessageBoxOptions]::RightAlign } else { [Windows.Forms.MessageBoxOptions]0 }
function Show-Msg($text, $buttons = 'OK', $icon = 'Information') {
    [Windows.Forms.MessageBox]::Show($text, $title, $buttons, $icon, 'Button1', $rtl)
}

# Not elevated (e.g. started from the Start menu or Settings > Apps without admin) -> ask for admin and run again
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $q = if ($Quiet) { ' -Quiet' } else { '' }
    try { Start-Process conhost.exe -Verb RunAs -ArgumentList "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"$q" } catch { }
    exit 0
}

if (-not $Quiet) {
    $msg = if ($fa) { "آیا Claude VPN Guard کامل حذف بشه؟`r`n`r`nبعد از حذف، Claude دیگه بدون VPN هم باز میشه و هیچ محافظتی نداره. گزارش‌ها و تنظیمات هم پاک میشن." } else {
           "Remove Claude VPN Guard completely?`r`n`r`nAfter this, Claude also opens without the VPN and is not protected any more. Reports and settings are deleted too." }
    if ((Show-Msg $msg 'YesNo' 'Question') -ne 'Yes') { exit 0 }
}

$installDir = Join-Path $env:ProgramFiles 'ClaudeVpnGuard'
$dataDir    = Join-Path $env:ProgramData 'ClaudeVpnGuard'

# 1) stop and remove the start-at-logon tasks and running copies
foreach ($tn in 'ClaudeVpnGuardWatchdog', 'ClaudeVpnGuard', 'ClaudeVpnGuardTray') {   # watchdog first, or it would lock Claude
    Stop-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction SilentlyContinue
}
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { ($_.CommandLine -like '*guard.ps1*' -or $_.CommandLine -like '*watchdog.ps1*' -or $_.CommandLine -like '*tray-icon.ps1*') -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

# 2) firewall + DNS rules
Get-NetFirewallRule -DisplayName 'ClaudeVpnGuard-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -like 'ClaudeVpnGuard*' } | ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force -ErrorAction SilentlyContinue }
Clear-DnsClientCache -ErrorAction SilentlyContinue
# browser block (only Claude's own entries; anything else the user or an admin set stays)
$doms = 'claude.ai', 'claude.com', 'anthropic.com', 'claudeusercontent.com', 'claudemcpcontent.com'
foreach ($k in 'HKLM:\SOFTWARE\Policies\Google\Chrome\URLBlocklist', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\URLBlocklist', 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\URLBlocklist') {
    if (-not (Test-Path $k)) { continue }
    $it = Get-Item $k; $keep = @($it.GetValueNames() | Where-Object { $_ -match '^\d+$' } | Sort-Object { [int]$_ } | ForEach-Object { [string]$it.GetValue($_) } | Where-Object { $doms -notcontains $_ })
    if ($keep.Count -eq 0) { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue; continue }
    foreach ($n in $it.GetValueNames()) { if ($n -match '^\d+$') { Remove-ItemProperty $k -Name $n } }
    $i = 0; foreach ($v in $keep) { $i++; New-ItemProperty $k -Name "$i" -Value $v -PropertyType String -Force | Out-Null }
}
$ik = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$po = [string](Get-ItemProperty $ik -Name ProxyOverride -ErrorAction SilentlyContinue).ProxyOverride
$bh = @(foreach ($x in $doms) { $x; "*.$x" })
$po2 = (@($po -split ';' | Where-Object { $_ -and $bh -notcontains $_ })) -join ';'
if ($po2 -ne $po) { Set-ItemProperty $ik -Name ProxyOverride -Value $po2 }

# 3) test logging back to Windows defaults (only if it was turned on with setup.ps1 -EnableLogging)
if (Test-Path (Join-Path $dataDir 'logging-enabled.flag')) {
    Set-NetFirewallProfile -Profile Domain,Private,Public -LogBlocked False -LogAllowed False -LogFileName '%systemroot%\system32\LogFiles\Firewall\pfirewall.log'
    auditpol /set /subcategory:"{0CCE9226-69AE-11D9-BED3-505054503030}" /success:disable /failure:disable | Out-Null
    auditpol /set /subcategory:"{0CCE9225-69AE-11D9-BED3-505054503030}" /success:disable /failure:disable | Out-Null
}

# 4) shortcuts, Start menu folder, "Installed apps" entry
$user = (Get-CimInstance Win32_ComputerSystem).UserName
$desktops = @([Environment]::GetFolderPath('Desktop'))
if ($user) {
    try {
        $sid = (New-Object System.Security.Principal.NTAccount($user)).Translate([System.Security.Principal.SecurityIdentifier]).Value
        $pp = (Get-CimInstance Win32_UserProfile | Where-Object SID -eq $sid).LocalPath
        if ($pp) { $desktops += "$pp\Desktop" }
    } catch { }
}
foreach ($d in $desktops | Select-Object -Unique) {
    foreach ($n in 'Claude (VPN).lnk', 'Claude VPN Guard.lnk') { Remove-Item (Join-Path $d $n) -Force -ErrorAction SilentlyContinue }
}
Remove-Item (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Claude VPN Guard') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ClaudeVpnGuard' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item 'HKCU:\Software\Classes\AppUserModelId\ClaudeVpnGuard.Shield' -Recurse -Force -ErrorAction SilentlyContinue   # notification name

# 5) files: settings + reports, then the program folder
Remove-Item $dataDir -Recurse -Force -ErrorAction SilentlyContinue
if ($PSScriptRoot -eq $installDir) {
    # this script runs from the folder being deleted -> delete it a moment after we exit
    Start-Process conhost.exe -ArgumentList "--headless cmd.exe /c ping -n 3 127.0.0.1 >nul & rmdir /s /q `"$installDir`""
} else {
    Remove-Item $installDir -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not $Quiet) {
    Show-Msg $(if ($fa) { "Claude VPN Guard کامل حذف شد." } else { "Claude VPN Guard was removed completely." }) | Out-Null
}
