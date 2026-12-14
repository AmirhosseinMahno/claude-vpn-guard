# Claude VPN Guard - opens Claude Desktop, but only if the VPN is connected AND the exit IP is an allowed one.
# Used by the "Claude (VPN)" shortcut on the desktop and in the Start menu.
# It answers at once from the guard's own status (status.json, written at least every 2 s). This is only a
# convenience: the protection itself is the guard, which closes Claude anyway whenever the IP is not right.
Add-Type -AssemblyName System.Windows.Forms
$guard = Join-Path $PSScriptRoot 'guard.ps1'
$dataDir = Join-Path $env:ProgramData 'ClaudeVpnGuard'
# messages in the language chosen for the shield (language.txt: fa or en)
$fa = $true; try { $fa = ([IO.File]::ReadAllText((Join-Path $dataDir 'language.txt'))).Trim() -ne 'en' } catch { }
$rtl = if ($fa) { [Windows.Forms.MessageBoxOptions]::RtlReading -bor [Windows.Forms.MessageBoxOptions]::RightAlign } else { [Windows.Forms.MessageBoxOptions]0 }
function Show-Msg($text, $icon) { [Windows.Forms.MessageBox]::Show($text, 'Claude VPN Guard', 'OK', $icon, 'Button1', $rtl) | Out-Null }

function Read-GuardStatus {
    foreach ($try in 1..3) {
        try {
            $s = [IO.File]::ReadAllText((Join-Path $dataDir 'status.json')) | ConvertFrom-Json
            if (((Get-Date) - [DateTime]::Parse($s.time)).TotalSeconds -le 6) { return $s }
            return $null
        } catch { Start-Sleep -Milliseconds 50 }
    }
    return $null
}

$s = Read-GuardStatus
# the guard is re-checking right now (network just changed): wait for its answer, at most 6 s
$until = (Get-Date).AddSeconds(6)
while ($s -and -not $s.allowed -and $s.why -eq 'netchange' -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 300; $s = Read-GuardStatus }

if ($s) {
    if (-not $s.allowed) {
        $allowed = @($s.allowedIPs) -join ', '
        $why = switch ($s.why) {
            'novpn'     { if ($fa) { 'VPN وصل نیست.' } else { 'The VPN is not connected.' } }
            'wrong'     { if ($fa) { "VPN به سروری وصله که IP اش ($($s.exitIP)) با IP مجاز ($allowed) یکی نیست." } else { "The VPN is on a server whose IP ($($s.exitIP)) is not the allowed one ($allowed)." } }
            'split'     { if ($fa) { "سرور Claude یه IP دیگه می‌بینه ($($s.exitIP))." } else { "Claude's server sees another IP ($($s.exitIP))." } }
            'noanswer'  { if ($fa) { 'از داخل VPN جوابی نمیاد (اینترنت یا VPN قطعه).' } else { 'Nothing answers through the VPN (the internet or the VPN is down).' } }
            'noallowed' { if ($fa) { 'هنوز IP مجازی تنظیم نشده (از منوی آیکون سپر کنار ساعت تنظیمش کن).' } else { 'No allowed IP is set yet (set it from the shield icon menu next to the clock).' } }
            default     { if ($fa) { 'IP هنوز تأیید نشده. چند ثانیه دیگه دوباره امتحان کن.' } else { 'The IP is not verified yet. Try again in a few seconds.' } }
        }
        $msg = if ($fa) { "Claude باز نشد.`r`n$why`r`nاول VPN رو به سرور درست وصل کن، بعد دوباره امتحان کن." } else { "Claude was not opened.`r`n$why`r`nConnect the right VPN server first, then try again." }
        Show-Msg $msg 'Warning'
        exit 1
    }
} else {
    # no fresh status: the guard is not running. Check the slow way, and start it.
    & $guard -Check | Out-Null
    if ($LASTEXITCODE -ne 0) {
        $msg = if ($fa) { "Claude باز نشد، چون VPN وصل نیست یا IP تو با IP مجاز یکی نیست.`r`nاول VPN رو به سرور درست وصل کن، بعد دوباره امتحان کن." } else {
               "Claude was not opened: the VPN is not connected, or your IP is not the allowed one.`r`nConnect the right VPN server first, then try again." }
        Show-Msg $msg 'Warning'
        exit 1
    }
    # make sure the guard is running (it exits on its own if it already runs)
    schtasks.exe /Run /TN ClaudeVpnGuard | Out-Null
}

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
Show-Msg $msg 'Information'
exit 1
