# Claude VPN Guard - opens Claude Desktop, but only if the VPN is connected AND the exit IP is an allowed one.
# Used by the "Claude (VPN)" shortcut on the desktop and in the Start menu.
Add-Type -AssemblyName System.Windows.Forms
$guard = Join-Path $PSScriptRoot 'guard.ps1'
# messages in the language chosen for the shield (language.txt: fa or en)
$fa = $true; try { $fa = ([IO.File]::ReadAllText((Join-Path $env:ProgramData 'ClaudeVpnGuard\language.txt'))).Trim() -ne 'en' } catch { }
$rtl = if ($fa) { [Windows.Forms.MessageBoxOptions]::RtlReading -bor [Windows.Forms.MessageBoxOptions]::RightAlign } else { [Windows.Forms.MessageBoxOptions]0 }

& $guard -Check | Out-Null
if ($LASTEXITCODE -ne 0) {
    $msg = if ($fa) { "Claude باز نشد، چون VPN وصل نیست یا IP تو با IP مجاز یکی نیست.`r`nاول VPN رو به سرور درست وصل کن، بعد دوباره امتحان کن." } else {
           "Claude was not opened: the VPN is not connected, or your IP is not the allowed one.`r`nConnect the right VPN server first, then try again." }
    [Windows.Forms.MessageBox]::Show($msg, 'Claude VPN Guard', 'OK', 'Warning', 'Button1', $rtl) | Out-Null
    exit 1
}

# make sure the guard is running (it exits on its own if it already runs)
schtasks.exe /Run /TN ClaudeVpnGuard | Out-Null

# Claude Desktop: Microsoft Store / MSIX version first, then the classic installer locations
$app = Get-StartApps -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Claude' -and $_.AppID -match '!' } | Select-Object -First 1
if ($app) { Start-Process "shell:AppsFolder\$($app.AppID)"; exit 0 }
$exe = "$env:LOCALAPPDATA\AnthropicClaude\claude.exe", "$env:LOCALAPPDATA\Programs\Claude\Claude.exe", "$env:ProgramFiles\Claude\Claude.exe" |
       Where-Object { Test-Path $_ } | Select-Object -First 1
if ($exe) { Start-Process $exe; exit 0 }
$app = Get-StartApps -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1
if ($app) { Start-Process "shell:AppsFolder\$($app.AppID)"; exit 0 }

$msg = if ($fa) { "برنامه‌ی Claude Desktop روی این کامپیوتر پیدا نشد.`r`nاول از سایت claude.ai/download نصبش کن." } else {
       "Claude Desktop was not found on this computer.`r`nInstall it first from claude.ai/download." }
[Windows.Forms.MessageBox]::Show($msg, 'Claude VPN Guard', 'OK', 'Information', 'Button1', $rtl) | Out-Null
exit 1
