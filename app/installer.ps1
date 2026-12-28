# Claude VPN Guard - install window (started by Install.bat, as Administrator).
# Persian / English. Asks for the allowed exit IP, then runs setup.ps1 and shows the progress.
param([switch]$Preview, [string]$PreviewOut, [string]$PreviewLang = 'fa')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }
if (-not ('CvgInstDpi' -as [type])) {
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CvgInstDpi { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s); }'
}
[void][CvgInstDpi]::SetProcessDPIAware()
$g0 = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $Scale = $g0.DpiX / 96.0; $g0.Dispose()
function S([double]$v) { [int][Math]::Round($v * $Scale) }

$App      = $PSScriptRoot
$Setup    = Join-Path $App 'setup.ps1'
$Guard    = Join-Path $App 'guard.ps1'
$DataDir  = Join-Path $env:ProgramData 'ClaudeVpnGuard'
$Version  = '1.4.0'
$Tmp      = Join-Path $env:TEMP ("cvg-install-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# ---------------- texts ----------------
$T = @{
 fa = @{
  title = 'نصب Claude VPN Guard'; sub = "نسخه‌ی $Version  ·  ابزار رایگان و غیررسمی"
  intro = "این ابزار Claude رو فقط وقتی آزاد می‌ذاره که VPN وصل باشه و IP خروجی همون IP مجاز تو باشه.`r`nاگه VPN قطع بشه یا IP عوض بشه، Claude در کسری از ثانیه مسدود میشه.`r`nراهنما دقیق میگه چی تضمین میشه و چی نه."
  status = 'وضعیت الان'; checking = 'در حال بررسی VPN و IP فعلی...'
  vpnOk = 'یه VPN وصل پیدا شد'; vpnNo = 'هیچ VPN وصلی پیدا نشد'
  ipNow = 'IP فعلی تو:'; ipNone = 'معلوم نیست'
  vpnHelp = 'اول VPN رو به سروری که می‌خوای وصل کن، بعد «بررسی دوباره» رو بزن.'
  recheck = 'بررسی دوباره'
  ipLabel = 'IP مجاز برای Claude'
  ipHint = 'Claude فقط با همین IP کار می‌کنه. برای چند IP، با کاما جداشون کن.'
  useNow = 'همین IP فعلی'
  install = 'نصب'; update = 'به‌روزرسانی'; cancel = 'انصراف'
  errEmpty = 'یه IP بنویس، یا «همین IP فعلی» رو بزن.'
  errBad = 'این IP درست نیست: {0}  (مثال درست: 203.0.113.10)'
  warnNoVpn = 'VPN وصل نیست. نصب انجام میشه، ولی تا وقتی با همین IP وصل نشی، Claude کار نمی‌کنه. ادامه بدم؟'
  installing = 'در حال نصب...'; wait = 'چند ثانیه صبر کن. این پنجره رو نبند.'
  s_stop = 'بستن نسخه‌ی قبلی (اگه بود)'; s_copy = 'کپی فایل‌های برنامه'; s_data = 'ساخت پوشه‌ی تنظیمات و گزارش'
  s_ip = 'ذخیره‌ی IP مجاز'; s_firewall = 'ساخت قانون‌های فایروال و DNS'; s_tasks = 'اجرای خودکار با روشن شدن ویندوز'
  s_shortcuts = 'ساخت میان‌برها روی دسکتاپ و منوی استارت'; s_register = 'ثبت در لیست برنامه‌های ویندوز'; s_start = 'روشن کردن نگهبان'
  doneTitle = 'نصب تموم شد'
  doneText = "• یه سپر کنار ساعت ویندوز اومده: سبز یعنی Claude آزاده، قرمز یعنی مسدوده.`r`n`r`n• برای باز کردن Claude، از آیکون «Claude (VPN)» روی دسکتاپ استفاده کن.`r`n`r`n• برای عوض کردن IP مجاز یا دیدن گزارش، روی سپر کنار ساعت کلیک کن. اگه سپر رو بستی، با آیکون «Claude VPN Guard» روی دسکتاپ برمی‌گرده.`r`n`r`n• نگهبان با هر بار روشن شدن ویندوز خودش اجرا میشه. اگه یه وقت از کار بیفته، «نگهبانِ نگهبان» Claude رو همه‌جا می‌بنده تا برگرده."
  openGuide = 'باز کردن راهنما'; finish = 'پایان'
  failTitle = 'نصب انجام نشد'; failText = 'یه مشکل پیش اومد. متن خطا پایینه. اگه نتونستی حلش کنی، همین متن رو برای سازنده بفرست.'
  close = 'بستن'; lang = 'English'
  warn_guard = 'نگهبان دیر روشن شد. اگه تا یه دقیقه‌ی دیگه سپر کنار ساعت نیومد، یه بار ویندوز رو ری‌استارت کن.'
  warn_fw = 'قانون فایروال ساخته نشد. لطفاً ویندوز رو ری‌استارت کن و دوباره نصب کن.'
 }
 en = @{
  title = 'Install Claude VPN Guard'; sub = "Version $Version  ·  free, unofficial tool"
  intro = 'Claude is allowed only while the VPN is connected and the exit IP is your allowed IP. If the VPN drops or the IP changes, Claude is blocked within a fraction of a second. The guide says exactly what is and is not guaranteed.'
  status = 'Current status'; checking = 'Checking the VPN and your current IP...'
  vpnOk = 'A connected VPN was found'; vpnNo = 'No connected VPN was found'
  ipNow = 'Your current IP:'; ipNone = 'unknown'
  vpnHelp = 'Connect your VPN to the server you want first, then press "Check again".'
  recheck = 'Check again'
  ipLabel = 'Allowed IP for Claude'
  ipHint = 'Claude will only work with this IP. For several IPs, separate them with commas.'
  useNow = 'Use current IP'
  install = 'Install'; update = 'Update'; cancel = 'Cancel'
  errEmpty = 'Type an IP, or press "Use current IP".'
  errBad = 'This is not a valid IP: {0}  (valid example: 203.0.113.10)'
  warnNoVpn = 'The VPN is not connected. Installing is fine, but Claude will not work until you connect with this IP. Continue?'
  installing = 'Installing...'; wait = 'Please wait a few seconds. Do not close this window.'
  s_stop = 'Stopping the old version (if any)'; s_copy = 'Copying program files'; s_data = 'Creating the settings and report folder'
  s_ip = 'Saving the allowed IP'; s_firewall = 'Creating firewall and DNS rules'; s_tasks = 'Starting automatically with Windows'
  s_shortcuts = 'Creating desktop and Start menu shortcuts'; s_register = 'Adding to the Windows apps list'; s_start = 'Starting the guard'
  doneTitle = 'Installation finished'
  doneText = "• A shield is now next to the Windows clock: green = Claude is allowed, red = Claude is blocked.`r`n`r`n• To open Claude, use the ""Claude (VPN)"" icon on your desktop.`r`n`r`n• To change the allowed IP or see the report, click the shield next to the clock. If you close the shield, the ""Claude VPN Guard"" desktop icon brings it back.`r`n`r`n• The guard starts by itself every time Windows starts. If it ever stops, a backup watchdog blocks Claude everywhere until it is back."
  openGuide = 'Open the guide'; finish = 'Finish'
  failTitle = 'Installation failed'; failText = 'Something went wrong. The error is below. If you cannot fix it, send this text to the author.'
  close = 'Close'; lang = 'فارسی'
  warn_guard = 'The guard started slowly. If the shield does not appear next to the clock within a minute, restart Windows once.'
  warn_fw = 'The firewall rules were not created. Please restart Windows and install again.'
 }
}
$StepKeys = 'stop', 'copy', 'data', 'ip', 'firewall', 'tasks', 'shortcuts', 'register', 'start'
$script:L = if ($Preview) { $PreviewLang } else { 'fa' }
# an update starts in the language chosen last time
if (-not $Preview) { try { if (([IO.File]::ReadAllText((Join-Path $env:ProgramData 'ClaudeVpnGuard\language.txt'))).Trim() -eq 'en') { $script:L = 'en' } } catch { } }
function Tx($k) { $T[$script:L][$k] }

# ---------------- look ----------------
$dark = $false
try { $dark = (Get-ItemPropertyValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'AppsUseLightTheme') -eq 0 } catch { }
$C = if ($dark) {
    @{ Back = [Drawing.Color]::FromArgb(32, 32, 32); Card = [Drawing.Color]::FromArgb(43, 43, 43); Fore = [Drawing.Color]::FromArgb(240, 240, 240)
       Sub = [Drawing.Color]::FromArgb(170, 170, 170); Border = [Drawing.Color]::FromArgb(70, 70, 70); Btn = [Drawing.Color]::FromArgb(55, 55, 55)
       Accent = [Drawing.Color]::FromArgb(76, 194, 255); AccentFore = [Drawing.Color]::FromArgb(0, 0, 0)
       Ok = [Drawing.Color]::FromArgb(108, 203, 95); Bad = [Drawing.Color]::FromArgb(255, 120, 120); Warn = [Drawing.Color]::FromArgb(252, 200, 80) }
} else {
    @{ Back = [Drawing.Color]::FromArgb(250, 250, 250); Card = [Drawing.Color]::White; Fore = [Drawing.Color]::FromArgb(26, 26, 26)
       Sub = [Drawing.Color]::FromArgb(96, 96, 96); Border = [Drawing.Color]::FromArgb(220, 220, 220); Btn = [Drawing.Color]::FromArgb(240, 240, 240)
       Accent = [Drawing.Color]::FromArgb(0, 103, 192); AccentFore = [Drawing.Color]::White
       Ok = [Drawing.Color]::FromArgb(16, 124, 16); Bad = [Drawing.Color]::FromArgb(196, 43, 28); Warn = [Drawing.Color]::FromArgb(157, 93, 0) }
}
$fam = 'Segoe UI'; $famBold = 'Segoe UI Semibold'
$installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object Name
if ($installed -contains 'Vazirmatn') { $fam = 'Vazirmatn'; $famBold = if ($installed -contains 'Vazirmatn Medium') { 'Vazirmatn Medium' } else { 'Vazirmatn' } }
function F([double]$size, [switch]$Bold) { $n = if ($Bold) { $famBold } else { $fam }; New-Object System.Drawing.Font($n, $size) }

# ---------------- layout helpers ----------------
# every control is placed with LEFT-TO-RIGHT coordinates; in Persian the X is mirrored
$W = 560; $H = 540
$script:Placed = New-Object System.Collections.ArrayList
function Put($ctl, $parent, $x, $y, $w, $h) {
    $ctl.Size = New-Object Drawing.Size((S $w), (S $h))
    [void]$script:Placed.Add(@{ C = $ctl; X = $x; Y = $y; W = $w; PW = $parent.Tag })
    $parent.Controls.Add($ctl); return $ctl
}
function New-Lbl($font, $color) {
    $l = New-Object Windows.Forms.Label; $l.Font = $font; $l.ForeColor = $color; $l.BackColor = [Drawing.Color]::Transparent
    $l.AutoSize = $false; $l.UseMnemonic = $false; return $l
}
function New-Btn($accent) {
    $b = New-Object Windows.Forms.Button; $b.FlatStyle = 'Flat'; $b.Font = F 9.5; $b.Cursor = 'Hand'
    if ($accent) { $b.BackColor = $C.Accent; $b.ForeColor = $C.AccentFore; $b.FlatAppearance.BorderColor = $C.Accent }
    else { $b.BackColor = $C.Btn; $b.ForeColor = $C.Fore; $b.FlatAppearance.BorderColor = $C.Border }
    return $b
}
function New-Page { $p = New-Object Windows.Forms.Panel; $p.Location = New-Object Drawing.Point(0, (S 92)); $p.Size = New-Object Drawing.Size((S $W), (S ($H - 92))); $p.BackColor = $C.Back; $p.Tag = $W; $p.Visible = $false; return $p }

# ---------------- window ----------------
$f = New-Object Windows.Forms.Form
$f.Text = 'Claude VPN Guard'; $f.ClientSize = New-Object Drawing.Size((S $W), (S $H)); $f.FormBorderStyle = 'FixedSingle'
$f.MaximizeBox = $false; $f.StartPosition = 'CenterScreen'; $f.BackColor = $C.Back; $f.Font = F 9.5; $f.Tag = $W
try { $f.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon("$env:SystemRoot\System32\SecurityHealthSystray.exe") } catch { }
$f.add_HandleCreated({ if ($dark) { $v = 1; [void][CvgInstDpi]::DwmSetWindowAttribute($f.Handle, 20, [ref]$v, 4) } })

$title = Put (New-Lbl (F 15 -Bold) $C.Fore) $f 28 20 400 36
$sub   = Put (New-Lbl (F 9) $C.Sub) $f 28 56 400 22
$langB = Put (New-Btn $false) $f 444 24 88 30
$langB.Font = F 9
$line = New-Object Windows.Forms.Panel; $line.BackColor = $C.Border; $line.Location = New-Object Drawing.Point(0, (S 91)); $line.Size = New-Object Drawing.Size((S $W), 1); $f.Controls.Add($line)

# --- page 1: IP ---
$p1 = New-Page; $f.Controls.Add($p1)
$intro = Put (New-Lbl (F 9.5) $C.Fore) $p1 28 18 504 66
$card = Put (New-Object Windows.Forms.Panel) $p1 28 92 504 112
$card.BackColor = $C.Card; $card.Tag = 504
$card.add_Paint({ param($s, $e) $pen = New-Object Drawing.Pen($C.Border); $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1); $pen.Dispose() })
$stTitle = Put (New-Lbl (F 9 -Bold) $C.Sub) $card 16 10 300 22
$stVpn   = Put (New-Lbl (F 10 -Bold) $C.Sub) $card 16 34 330 24
$stIP    = Put (New-Lbl (F 9.5) $C.Fore) $card 16 60 330 24
$stHelp  = Put (New-Lbl (F 8.5) $C.Sub) $card 16 84 480 22
$recheck = Put (New-Btn $false) $card 368 34 120 32
$ipLbl  = Put (New-Lbl (F 10 -Bold) $C.Fore) $p1 28 220 504 24
$ipBox  = Put (New-Object Windows.Forms.TextBox) $p1 28 248 360 30
$ipBox.Font = New-Object Drawing.Font('Consolas', 12); $ipBox.BackColor = $C.Card; $ipBox.ForeColor = $C.Fore; $ipBox.BorderStyle = 'FixedSingle'; $ipBox.RightToLeft = 'No'
$useNow = Put (New-Btn $false) $p1 400 247 132 32
$ipHint = Put (New-Lbl (F 8.5) $C.Sub) $p1 28 284 504 22
$err    = Put (New-Lbl (F 9) $C.Bad) $p1 28 310 504 44
$btnInstall = Put (New-Btn $true) $p1 412 384 120 36
$btnCancel  = Put (New-Btn $false) $p1 284 384 120 36

# --- page 2: progress ---
$p2 = New-Page; $f.Controls.Add($p2)
$prTitle = Put (New-Lbl (F 12 -Bold) $C.Fore) $p2 28 18 504 30
$prWait  = Put (New-Lbl (F 9) $C.Sub) $p2 28 50 504 22
# progress bar drawn by us: the Windows one stayed an empty white strip (and ignores the dark theme)
$bar = Put (New-Object Windows.Forms.Panel) $p2 28 82 504 6
$bar.BackColor = $C.Border
$barFill = New-Object Windows.Forms.Panel; $barFill.BackColor = $C.Accent; $barFill.Width = 0; $bar.Controls.Add($barFill)
$script:BarMax = $StepKeys.Count
function Set-Bar([int]$v) {
    $v = [Math]::Min($script:BarMax, [Math]::Max(0, $v)); $w = [int]($bar.Width * $v / $script:BarMax)
    $barFill.Height = $bar.Height; $barFill.Width = $w
    $barFill.Left = if ($script:L -eq 'fa') { $bar.Width - $w } else { 0 }   # Persian fills from the right
}
$stepLbls = @{}; $yy = 106
foreach ($k in $StepKeys) { $stepLbls[$k] = Put (New-Lbl (F 9.5) $C.Sub) $p2 28 $yy 504 28; $yy += 30 }

# --- page 3: done ---
$p3 = New-Page; $f.Controls.Add($p3)
$dnTitle = Put (New-Lbl (F 15 -Bold) $C.Ok) $p3 28 22 504 40
$dnText  = Put (New-Lbl (F 9.5) $C.Fore) $p3 28 72 504 230
$dnWarn  = Put (New-Lbl (F 9) $C.Warn) $p3 28 304 504 60
$chkGuide = Put (New-Object Windows.Forms.CheckBox) $p3 28 388 300 28
$chkGuide.Checked = $true; $chkGuide.ForeColor = $C.Fore; $chkGuide.Font = F 9.5
$btnFinish = Put (New-Btn $true) $p3 412 384 120 36

# --- page 4: failed ---
$p4 = New-Page; $f.Controls.Add($p4)
$flTitle = Put (New-Lbl (F 15 -Bold) $C.Bad) $p4 28 22 504 40
$flText  = Put (New-Lbl (F 9.5) $C.Fore) $p4 28 70 504 48
$flBox   = Put (New-Object Windows.Forms.TextBox) $p4 28 124 504 240
$flBox.Multiline = $true; $flBox.ReadOnly = $true; $flBox.ScrollBars = 'Vertical'; $flBox.Font = New-Object Drawing.Font('Consolas', 9)
$flBox.BackColor = $C.Card; $flBox.ForeColor = $C.Fore; $flBox.RightToLeft = 'No'
$btnClose = Put (New-Btn $false) $p4 412 384 120 36

# ---------------- state ----------------
$script:Vpn = $null; $script:CurIP = $null; $script:Page = $p1
$script:Existing = @()
$af = Join-Path $DataDir 'config\allowed-exit-ips.txt'                   # since 1.3.0 (admin-only folder)
if (-not (Test-Path $af)) { $af = Join-Path $DataDir 'allowed-exit-ips.txt' }   # older versions
if (Test-Path $af) { $script:Existing = @(Get-Content $af | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' }) }
if ($script:Existing.Count) { $ipBox.Text = $script:Existing -join ', ' }
$script:DoneSteps = @{}; $script:Warnings = @()

function Set-Lang {
    $fa = $script:L -eq 'fa'
    foreach ($pl in $script:Placed) {
        $x = if ($fa) { $pl.PW - $pl.X - $pl.W } else { $pl.X }
        $pl.C.Location = New-Object Drawing.Point((S $x), (S $pl.Y))
        if ($pl.C -is [Windows.Forms.Label] -or $pl.C -is [Windows.Forms.CheckBox]) {
            $pl.C.RightToLeft = if ($fa) { 'Yes' } else { 'No' }
            if ($pl.C -is [Windows.Forms.Label]) { $pl.C.TextAlign = 'TopLeft' }   # mirrored to the right in RTL
        }
    }
    foreach ($b in $btnInstall, $btnCancel, $recheck, $useNow, $btnFinish, $btnClose, $langB) { $b.RightToLeft = if ($fa) { 'Yes' } else { 'No' } }
    $title.Text = Tx 'title'; $sub.Text = Tx 'sub'; $langB.Text = Tx 'lang'
    $intro.Text = Tx 'intro'; $stTitle.Text = Tx 'status'; $recheck.Text = Tx 'recheck'
    $ipLbl.Text = Tx 'ipLabel'; $ipHint.Text = Tx 'ipHint'; $useNow.Text = Tx 'useNow'
    $btnInstall.Text = if ($script:Existing.Count) { Tx 'update' } else { Tx 'install' }
    $btnCancel.Text = Tx 'cancel'
    $prTitle.Text = Tx 'installing'; $prWait.Text = Tx 'wait'
    foreach ($k in $StepKeys) { $mark = if ($script:DoneSteps[$k]) { '✓  ' } else { '•  ' }; $stepLbls[$k].Text = $mark + (Tx "s_$k") }
    $dnTitle.Text = (Tx 'doneTitle') + '  ✓'; $dnText.Text = Tx 'doneText'; $chkGuide.Text = Tx 'openGuide'; $btnFinish.Text = Tx 'finish'
    $dnWarn.Text = ($script:Warnings | ForEach-Object { Tx $_ }) -join "`r`n"
    $flTitle.Text = Tx 'failTitle'; $flText.Text = Tx 'failText'; $btnClose.Text = Tx 'close'
    Update-Status
    if ($err.Tag) { $err.Text = (Tx $err.Tag[0]) -f $err.Tag[1] }
}
function Update-Status {
    if ($null -eq $script:Vpn) { $stVpn.Text = Tx 'checking'; $stVpn.ForeColor = $C.Sub; $stIP.Text = ''; $stHelp.Text = ''; return }
    if ($script:Vpn) { $stVpn.Text = '●  ' + (Tx 'vpnOk'); $stVpn.ForeColor = $C.Ok; $stHelp.Text = '' }
    else { $stVpn.Text = '●  ' + (Tx 'vpnNo'); $stVpn.ForeColor = $C.Bad; $stHelp.Text = Tx 'vpnHelp' }
    $stIP.Text = (Tx 'ipNow') + '  ' + $(if ($script:CurIP) { $script:CurIP } else { Tx 'ipNone' })
    $useNow.Enabled = [bool]$script:CurIP
}
function Show-Page($p) { foreach ($x in $p1, $p2, $p3, $p4) { $x.Visible = ($x -eq $p) }; $script:Page = $p }

# ---------------- background jobs (child processes, polled by a timer) ----------------
$script:Job = $null
function Start-Child($kind, $argLine) {
    $out = Join-Path $Tmp "$kind.out"
    if (Test-Path $out) { Remove-Item $out -Force }
    # CreateNoWindow: no window at all (with Windows Terminal as the default terminal, a "hidden" console still shows one)
    $si = New-Object System.Diagnostics.ProcessStartInfo
    $si.FileName = "$env:SystemRoot\System32\cmd.exe"
    $si.Arguments = "/s /c `"powershell.exe -NoProfile -ExecutionPolicy Bypass -File $argLine > `"$out`" 2> `"$(Join-Path $Tmp "$kind.err")`"`""
    $si.UseShellExecute = $false; $si.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($si)
    $null = $p.Handle   # keeps the exit code readable later
    $script:Job = @{ Kind = $kind; P = $p; Out = $out; Seen = 0 }
}
function Read-Lines($file) {
    if (-not (Test-Path $file)) { return @() }
    try {
        $fs = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite'); $sr = New-Object IO.StreamReader($fs)
        $txt = $sr.ReadToEnd(); $sr.Close(); $fs.Close()
        return @($txt -split "`r?`n" | Where-Object { $_ -ne '' })
    } catch { return @() }
}
function Start-Check {
    $script:Vpn = $null; $script:CurIP = $null; Update-Status; $recheck.Enabled = $false
    Start-Child 'check' "`"$Guard`" -Check"
}
function Start-Install($ips) {
    Show-Page $p2; $langB.Enabled = $false
    $script:DoneSteps = @{}; Set-Lang
    Start-Child 'setup' "`"$Setup`" -AllowedIP `"$ips`" -Language $($script:L)"
}
$timer = New-Object Windows.Forms.Timer; $timer.Interval = 250
$timer.add_Tick({
    $j = $script:Job; if (-not $j) { return }
    $lines = Read-Lines $j.Out
    if ($j.Kind -eq 'check') {
        if (-not $j.P.HasExited) { return }
        $script:Job = $null; $recheck.Enabled = $true
        $script:Vpn = [bool]($lines | Where-Object { $_ -match '^VPN found\s*:\s*True' })
        $script:CurIP = $lines | ForEach-Object { if ($_ -match '^Exit IP\s*:\s*(\d+\.\d+\.\d+\.\d+)') { $Matches[1] } } | Select-Object -First 1
        if (-not $ipBox.Text -and $script:CurIP) { $ipBox.Text = $script:CurIP }
        Update-Status
        return
    }
    # setup: show each finished step
    for ($i = $j.Seen; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i]
        if ($ln -match '^STEP:(\w+)') {
            $idx = [array]::IndexOf($StepKeys, $Matches[1])
            for ($k = 0; $k -lt $idx; $k++) { $script:DoneSteps[$StepKeys[$k]] = $true }
            Set-Bar $idx
            $stepLbls[$Matches[1]].ForeColor = $C.Fore
        } elseif ($ln -match '^WARN:guard-slow') { $script:Warnings += 'warn_guard' }
        elseif ($ln -match '^WARN:no-firewall-rules') { $script:Warnings += 'warn_fw' }
    }
    $j.Seen = $lines.Count
    foreach ($k in $StepKeys) { $mark = if ($script:DoneSteps[$k]) { '✓  ' } else { '•  ' }; $stepLbls[$k].Text = $mark + (Tx "s_$k"); if ($script:DoneSteps[$k]) { $stepLbls[$k].ForeColor = $C.Ok } }
    if (-not $j.P.HasExited) { return }
    $script:Job = $null; $langB.Enabled = $true
    $ok = ($lines | Where-Object { $_ -like 'OK:done*' }) -and $j.P.ExitCode -eq 0
    if ($ok) {
        foreach ($k in $StepKeys) { $script:DoneSteps[$k] = $true }; Set-Bar $script:BarMax
        Set-Lang; Show-Page $p3
    } else {
        $errTxt = (Read-Lines (Join-Path $Tmp 'setup.err')) -join "`r`n"
        $flBox.Text = (($lines + @('', $errTxt)) -join "`r`n").Trim()
        Set-Lang; Show-Page $p4
    }
})

# ---------------- events ----------------
$langB.add_Click({ $script:L = if ($script:L -eq 'fa') { 'en' } else { 'fa' }; Set-Lang })
$recheck.add_Click({ Start-Check })
$useNow.add_Click({ if ($script:CurIP) { $ipBox.Text = $script:CurIP; $err.Text = ''; $err.Tag = $null } })
$btnCancel.add_Click({ $f.Close() })
$btnClose.add_Click({ $f.Close() })
$btnFinish.add_Click({
    if ($chkGuide.Checked) {
        $g = Join-Path $env:ProgramFiles ("ClaudeVpnGuard\" + $(if ($script:L -eq 'fa') { 'README.fa.md' } else { 'README.md' }))
        if (Test-Path $g) { Start-Process notepad.exe -ArgumentList "`"$g`"" }
    }
    $f.Close()
})
$btnInstall.add_Click({
    $list = @($ipBox.Text -split '[,;\s،]+' | Where-Object { $_ })
    if ($list.Count -eq 0) { $err.Tag = @('errEmpty', ''); $err.Text = Tx 'errEmpty'; return }
    foreach ($x in $list) {
        $okIp = $x -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$' -and (1..4 | ForEach-Object { [int]$Matches[$_] -le 255 }) -notcontains $false
        if (-not $okIp) { $err.Tag = @('errBad', $x); $err.Text = (Tx 'errBad') -f $x; return }
    }
    $err.Text = ''; $err.Tag = $null
    if (-not $script:Vpn) {
        $r = [Windows.Forms.MessageBox]::Show($f, (Tx 'warnNoVpn'), 'Claude VPN Guard', 'YesNo', 'Warning', 'Button2',
             $(if ($script:L -eq 'fa') { [Windows.Forms.MessageBoxOptions]::RtlReading -bor [Windows.Forms.MessageBoxOptions]::RightAlign } else { 0 }))
        if ($r -ne 'Yes') { return }
    }
    Start-Install ($list -join ',')
})
$f.AcceptButton = $btnInstall
$f.add_FormClosing({ param($s, $e) if ($script:Job -and $script:Job.Kind -eq 'setup' -and -not $script:Job.P.HasExited) { $e.Cancel = $true } })
$f.add_FormClosed({ $timer.Stop(); try { Remove-Item $Tmp -Recurse -Force } catch { } })

Set-Lang; Show-Page $p1

if ($Preview) {
    # render the pages to PNG files (for the docs / testing), no install
    $script:Existing = @(); Set-Lang   # as on a PC where it is not installed yet
    $script:Vpn = $true; $script:CurIP = '203.0.113.10'; $ipBox.Text = '203.0.113.10'; Update-Status
    $f.StartPosition = 'Manual'; $f.Location = New-Object Drawing.Point(-5000, -5000); $f.Show(); [Windows.Forms.Application]::DoEvents()
    function Save-Shot($name) { [Windows.Forms.Application]::DoEvents(); $b = New-Object Drawing.Bitmap $f.Width, $f.Height; $f.DrawToBitmap($b, (New-Object Drawing.Rectangle 0, 0, $f.Width, $f.Height)); $b.Save((Join-Path $PreviewOut "$name-$($script:L).png")); $b.Dispose() }
    Save-Shot 'installer-1-ip'
    $script:Vpn = $false; $script:CurIP = $null; Update-Status; Save-Shot 'installer-1-novpn'
    Show-Page $p2; foreach ($k in 'stop', 'copy', 'data', 'ip') { $script:DoneSteps[$k] = $true }; Set-Lang
    foreach ($k in $StepKeys) { if ($script:DoneSteps[$k]) { $stepLbls[$k].ForeColor = $C.Ok } }; $stepLbls['firewall'].ForeColor = $C.Fore; Set-Bar 4
    Save-Shot 'installer-2-progress'
    Show-Page $p3; Save-Shot 'installer-3-done'
    $f.Close(); exit 0
}

$timer.Start()
$f.add_Shown({ Start-Check })
[Windows.Forms.Application]::Run($f)
