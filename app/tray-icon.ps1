# Claude VPN Guard - tray icon (runs as the normal user, no admin needed).
# Only SHOWS what guard.ps1 decides (it reads status.json); the protection itself is in guard.ps1.
#   green shield = Claude allowed   red shield = Claude blocked   gray shield = guard not running
param([switch]$Preview, [string]$PreviewOut, [switch]$TestSave)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
# Sharp text on high-DPI screens: tell Windows this app draws at the real DPI itself
# (otherwise Windows stretches the windows like a picture and everything looks blurry).
Add-Type -Namespace GuardWin -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
try { [void][GuardWin.Dpi]::SetProcessDPIAware() } catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()
# Draw label/button text with the modern Windows text engine (ClearType, like the list),
# not the old GDI+ one that looks blurry. Must run before any window is created.
try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }
$Scale = 1.0
try { $gx = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $Scale = $gx.DpiX / 96.0; $gx.Dispose() } catch { }
function S([double]$v) { [int][Math]::Round($v * $Scale) }   # 96-DPI size -> real pixels

$Dir        = if ($env:ProgramFiles -and $PSScriptRoot -like "$env:ProgramFiles\*") { Join-Path $env:ProgramData 'ClaudeVpnGuard' } else { $PSScriptRoot }   # data folder (see guard.ps1)
$StatusFile = Join-Path $Dir 'status.json'
$CheckFlag  = Join-Path $Dir 'check-now.flag'
$EventsFile = Join-Path $Dir 'events.log'
$Launcher   = Join-Path $PSScriptRoot 'launch-claude.ps1'

if (-not $Preview) {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\ClaudeVpnGuardTray', [ref]$created)
    if (-not $created) {   # already running -> ask that copy to open the report window
        try { [System.IO.File]::WriteAllText((Join-Path $Dir 'open-report.flag'), '') } catch { }
        exit 0
    }
}

$ClosedFlag = Join-Path $Dir 'tray-closed.flag'   # written only when the user closes the shield from its menu
if (-not $Preview) { try { [System.IO.File]::Delete($ClosedFlag) } catch { } }

# Windows notifications decide left-to-right / right-to-left from the first letter. A line that starts
# with "Claude" or "VPN" was laid out left-to-right and the Persian words got mixed up.
# An invisible right-to-left mark at the start of every line fixes that.
function ConvertTo-Rtl([string]$s) { $m = [string][char]0x200F; return (($s -split "`r?`n") | ForEach-Object { $m + $_ }) -join "`n" }
function Show-Toast([string]$title, [string]$text, $icon) {
    $tray.ShowBalloonTip(4000, (ConvertTo-Rtl $title), (ConvertTo-Rtl $text), $icon)
}

# ---------- icon: shield with a check mark / cross / dash ----------
function New-GuardIcon([System.Drawing.Color]$Fill, [string]$Mark) {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddLines([System.Drawing.PointF[]]@(
        (New-Object System.Drawing.PointF 16, 1), (New-Object System.Drawing.PointF 29, 6),
        (New-Object System.Drawing.PointF 29, 15), (New-Object System.Drawing.PointF 16, 31),
        (New-Object System.Drawing.PointF 3, 15), (New-Object System.Drawing.PointF 3, 6)))
    $path.CloseFigure()
    $g.FillPath((New-Object System.Drawing.SolidBrush $Fill), $path)
    $g.DrawPath((New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(90, 0, 0, 0)), 1.5), $path)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), 3.6
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    switch ($Mark) {
        'check' { $g.DrawLines($pen, [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF 10, 15), (New-Object System.Drawing.PointF 14.5, 19.5), (New-Object System.Drawing.PointF 22, 10))) }
        'cross' { $g.DrawLine($pen, 11, 9, 21, 19); $g.DrawLine($pen, 21, 9, 11, 19) }
        default { $g.DrawLine($pen, 11, 14, 21, 14) }
    }
    $g.Dispose()
    return @{ Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon()); Bitmap = $bmp }
}
$Icons = @{
    ok      = New-GuardIcon ([System.Drawing.Color]::FromArgb(22, 163, 74))  'check'
    blocked = New-GuardIcon ([System.Drawing.Color]::FromArgb(220, 38, 38))  'cross'
    off     = New-GuardIcon ([System.Drawing.Color]::FromArgb(115, 115, 115)) 'dash'
}

# ---------- read the guard's status ----------
function Get-GuardStatus {
    try {
        $s = [System.IO.File]::ReadAllText($StatusFile) | ConvertFrom-Json
        $age = ((Get-Date) - [DateTime]::Parse($s.time)).TotalSeconds
        if ($age -gt 8) { return @{ State = 'off' } }   # guard writes every 2 s; stale -> not running
        $state = if ($s.allowed) { 'ok' } else { 'blocked' }
        return @{ State = $state; Why = $s.why; ExitIP = $s.exitIP; Country = "$($s.country)"; ForcedDone = "$($s.forcedDone)"; Allowed = @($s.allowedIPs); Claude = $s.claudeRunning }
    } catch { return @{ State = 'off' } }
}
# country code (from Cloudflare, the same servers Claude sits behind) -> Persian name
$CountryNames = @{
    NL='هلند'; DE='آلمان'; FI='فنلاند'; IE='ایرلند'; EE='استونی'; GB='انگلیس'; FR='فرانسه'; SE='سوئد'; NO='نروژ'; DK='دانمارک'
    CH='سوئیس'; AT='اتریش'; BE='بلژیک'; LU='لوکزامبورگ'; PL='لهستان'; CZ='چک'; ES='اسپانیا'; PT='پرتغال'; IT='ایتالیا'; LV='لتونی'
    LT='لیتوانی'; RO='رومانی'; BG='بلغارستان'; HU='مجارستان'; GR='یونان'; IS='ایسلند'; US='آمریکا'; CA='کانادا'; MX='مکزیک'; BR='برزیل'
    JP='ژاپن'; SG='سنگاپور'; HK='هنگ‌کنگ'; KR='کره جنوبی'; IN='هند'; AU='استرالیا'; NZ='نیوزیلند'; TR='ترکیه'; AE='امارات'; AM='ارمنستان'
    GE='گرجستان'; AZ='آذربایجان'; IR='ایران'; IQ='عراق'; RU='روسیه'; UA='اوکراین'; CN='چین'; KZ='قزاقستان'; MD='مولداوی'; RS='صربستان'
    CY='قبرس'; IL='اسرائیل'; SA='عربستان'; QA='قطر'; OM='عمان'; KW='کویت'; BH='بحرین'; ZA='آفریقای جنوبی'; EG='مصر'; HR='کرواسی'; SK='اسلواکی'; SI='اسلوونی'
}
function Get-CountryName([string]$code) {
    if (-not $code) { return '' }
    if ($CountryNames.ContainsKey($code)) { return $CountryNames[$code] }
    return $code
}
function Get-ReasonText($s) {
    switch ($s.Why) {
        'ok'        { 'VPN وصله و IP درسته' }
        'wrong'     { "IP خود VPN عوض شده: $($s.ExitIP)" }
        'novpn'     { 'VPN وصل نیست' }
        'split'     { "سرور Claude یه IP دیگه می‌بینه ($($s.ExitIP))" }
        'noanswer'  { 'VPN جواب نمیده' }
        'noallowed' { 'IP مجاز تنظیم نشده' }
        default     { 'در حال چک کردن IP...' }
    }
}

# ---------- menu look: compact, Windows 11 style, follows the Windows light/dark setting ----------
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Drawing.Drawing2D; using System.Windows.Forms; using System.Runtime.InteropServices;
public class GuardMenuRenderer : ToolStripProfessionalRenderer {
    public Color Back, Border, Hover, Fore, Sub, Line;
    public GuardMenuRenderer(bool dark) {
        RoundedEdges = false;
        if (dark) { Back = Color.FromArgb(43,43,43); Border = Color.FromArgb(62,62,62); Hover = Color.FromArgb(58,58,58);
                    Fore = Color.FromArgb(240,240,240); Sub = Color.FromArgb(150,150,150); Line = Color.FromArgb(62,62,62); }
        else      { Back = Color.FromArgb(249,249,249); Border = Color.FromArgb(224,224,224); Hover = Color.FromArgb(235,235,235);
                    Fore = Color.FromArgb(28,28,28); Sub = Color.FromArgb(112,112,112); Line = Color.FromArgb(230,230,230); }
    }
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e) { using (var b = new SolidBrush(Back)) e.Graphics.FillRectangle(b, e.AffectedBounds); }
    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) { using (var p = new Pen(Border)) e.Graphics.DrawRectangle(p, 0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1); }
    protected override void OnRenderImageMargin(ToolStripRenderEventArgs e) { }
    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) {
        if (!e.Item.Selected || !e.Item.Enabled) return;
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        var r = new Rectangle(4, 1, e.Item.Width - 9, e.Item.Height - 2);
        using (var path = new GraphicsPath()) {
            int d = 8;
            path.AddArc(r.X, r.Y, d, d, 180, 90); path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); path.AddArc(r.X, r.Bottom - d, d, d, 90, 90); path.CloseFigure();
            using (var b = new SolidBrush(Hover)) e.Graphics.FillPath(b, path);
        }
    }
    protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e) {
        int y = e.Item.Height / 2; using (var p = new Pen(Line)) e.Graphics.DrawLine(p, 10, y, e.Item.Width - 10, y);
    }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
        Color c = (e.Item.Tag is Color) ? (Color)e.Item.Tag : (e.Item.Enabled ? Fore : Sub);
        TextRenderer.DrawText(e.Graphics, e.Text, e.TextFont, e.TextRectangle, c, e.TextFormat);
    }
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);
    public static void RoundCorners(IntPtr h) { int v = 2; try { DwmSetWindowAttribute(h, 33, ref v, 4); } catch { } }   // Windows 11 rounded window
    public static void DarkTitleBar(IntPtr h, bool dark) { int v = dark ? 1 : 0; try { DwmSetWindowAttribute(h, 20, ref v, 4); } catch { } }
}
'@
function Test-DarkTheme {
    try { (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0 } catch { $false }
}
$GlyphFont = if ((New-Object System.Drawing.Text.InstalledFontCollection).Families.Name -contains 'Segoe Fluent Icons') { 'Segoe Fluent Icons' } else { 'Segoe MDL2 Assets' }
function New-Glyph([string]$Code, [System.Drawing.Color]$Color) {
    $n = S 16
    $bmp = New-Object System.Drawing.Bitmap $n, $n
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $f = New-Object System.Drawing.Font($GlyphFont, [float](12.5 * $Scale), [System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $g.DrawString([string][char][Convert]::ToInt32($Code, 16), $f, (New-Object System.Drawing.SolidBrush $Color), (New-Object System.Drawing.RectangleF 0, 0, $n, $n), $sf)
    $g.Dispose(); return $bmp
}

# ---------- name shown on Windows notifications: "Claude VPN Guard" (not "Windows PowerShell") ----------
# Windows names a notification after the program's app id. Give this process its own id and
# register a name + icon for it (for the current user). Must happen before the tray icon is created.
if (-not $Preview) {
    try {
        $AppId = 'ClaudeVpnGuard.Shield'
        $png = Join-Path $Dir 'shield.png'
        $big = New-Object System.Drawing.Bitmap 64, 64
        $g = [System.Drawing.Graphics]::FromImage($big); $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($Icons['ok'].Bitmap, 0, 0, 64, 64); $g.Dispose(); $big.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $big.Dispose()
        $key = "HKCU:\Software\Classes\AppUserModelId\$AppId"
        if (-not (Test-Path $key)) { New-Item $key -Force | Out-Null }
        Set-ItemProperty $key -Name DisplayName -Value 'Claude VPN Guard'
        Set-ItemProperty $key -Name IconUri -Value $png
        if (-not ('CvgShell' -as [type])) {
            Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class CvgShell { [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id); }'
        }
        [void][CvgShell]::SetCurrentProcessExplicitAppUserModelID($AppId)
    } catch { }
}

# ---------- tray icon + menu ----------
$tray = New-Object System.Windows.Forms.NotifyIcon
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.RightToLeft = 'Yes'
$menu.ShowCheckMargin = $false; $menu.ShowImageMargin = $true
$menu.Padding = New-Object System.Windows.Forms.Padding(0, (S 5), 0, (S 5))
$menu.ImageScalingSize = New-Object System.Drawing.Size((S 16), (S 16))
# Persian font: Vazirmatn if installed, otherwise Segoe UI
$families = (New-Object System.Drawing.Text.InstalledFontCollection).Families.Name
if ($families -contains 'Vazirmatn') {
    $menu.Font = New-Object System.Drawing.Font('Vazirmatn', 8.5)
    $FontTitle = if ($families -contains 'Vazirmatn Medium') { New-Object System.Drawing.Font('Vazirmatn Medium', 9) } else { New-Object System.Drawing.Font('Vazirmatn', 9, [System.Drawing.FontStyle]::Bold) }
    $FontSub   = New-Object System.Drawing.Font('Vazirmatn', 7.75)
} else {
    $menu.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $FontTitle = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
    $FontSub   = New-Object System.Drawing.Font('Segoe UI', 8.25)
}

function New-Label($font) {
    $l = New-Object System.Windows.Forms.ToolStripLabel
    $l.Font = $font; $l.Margin = New-Object System.Windows.Forms.Padding((S 12), 0, (S 12), 0); $l.TextAlign = 'MiddleRight'
    [void]$menu.Items.Add($l); return $l
}
$miStatus = New-Label $FontTitle          # e.g. "Claude آزاده"   (colored)
$miReason = New-Label $FontSub            # e.g. "VPN وصله · IP درسته"
$miIP     = New-Label $FontSub            # e.g. "IP: 203.0.113.10"
$miCountry = New-Label $FontSub           # e.g. "Claude تو رو در هلند می‌بینه"
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
function New-Action($text) {
    $i = New-Object System.Windows.Forms.ToolStripMenuItem $text
    $i.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
    [void]$menu.Items.Add($i); return $i
}
$miOpen  = New-Action 'باز کردن Claude'
$miFull  = New-Action 'بررسی کامل'
$miCheck = New-Action 'چک دوباره IP'
$miSetIP = New-Action 'تغییر IP مجاز…'
$miLog   = New-Action 'گزارش'
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miExit  = New-Action 'بستن آیکون'

function Set-MenuTheme {
    $dark = Test-DarkTheme
    $r = New-Object GuardMenuRenderer $dark
    $menu.Renderer = $r
    $script:Accent = @{
        ok      = if ($dark) { [System.Drawing.Color]::FromArgb(74, 222, 128) }  else { [System.Drawing.Color]::FromArgb(21, 128, 61) }
        blocked = if ($dark) { [System.Drawing.Color]::FromArgb(248, 113, 113) } else { [System.Drawing.Color]::FromArgb(185, 28, 28) }
        off     = $r.Sub
    }
    $miReason.Tag = $r.Sub; $miIP.Tag = $r.Sub; $miCountry.Tag = $r.Sub
    $miOpen.Image  = New-Glyph 'E8A7' $r.Fore   # open
    $miFull.Image  = New-Glyph 'EA18' $r.Fore   # shield
    $miCheck.Image = New-Glyph 'E72C' $r.Fore   # refresh
    $miSetIP.Image = New-Glyph 'E70F' $r.Fore   # edit
    $miLog.Image   = New-Glyph 'E8A5' $r.Fore   # document
    $miExit.Image  = New-Glyph 'E711' $r.Sub    # close
}
Set-MenuTheme
$menu.add_Opening({ Set-MenuTheme; [void](Update-Tray) })
$menu.add_Opened({ [GuardMenuRenderer]::RoundCorners($menu.Handle) })

$miOpen.add_Click({ Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Launcher`"" })
$miCheck.add_Click({ Start-IPCheck })
$script:KeepOpen = $false
$menu.add_ItemClicked({ param($s, $e) $script:KeepOpen = ($e.ClickedItem -eq $miCheck) })
$menu.add_Closing({ param($s, $e)
    if ($e.CloseReason -eq 'ItemClicked' -and $script:KeepOpen) { $e.Cancel = $true }
    $script:KeepOpen = $false
})
$menu.add_Closed({ if (-not $script:CheckReq) { $miCheck.Text = 'چک دوباره IP' } })
$script:CheckReq = $null; $script:CheckDone = $null
function Start-IPCheck {
    if ($script:CheckReq) { return }
    $script:CheckReq = Get-Date; $script:CheckDone = $null
    try { [System.IO.File]::WriteAllText($CheckFlag, '1') } catch { }
    $miCheck.Text = 'در حال چک کردن…'
    [void](Update-Tray); $checkTimer.Start()
}
# fast timer while a check is running (the normal one ticks every 0.5 s)
$checkTimer = New-Object System.Windows.Forms.Timer; $checkTimer.Interval = 150
$checkTimer.add_Tick({
    [void](Update-Tray)
    if (-not $script:CheckReq -and $script:CheckDone -and ((Get-Date) - $script:CheckDone).TotalSeconds -ge 4) {
        $miCheck.Text = 'چک دوباره IP'; $script:CheckDone = $null; $checkTimer.Stop()
    }
})
$miLog.add_Click({ Show-LogWindow })
$miFull.add_Click({ Show-FullCheckWindow })
$miSetIP.add_Click({ Show-ChangeIPDialog })
$miExit.add_Click({
    $msg = "سپر کنار ساعت بسته میشه، ولی نگهبان همچنان کار می‌کنه و از Claude محافظت می‌کنه.`r`n`r`nبرای باز کردن دوباره‌ی سپر:`r`nروی آیکون «Claude VPN Guard» روی دسکتاپ دابل‌کلیک کن (یا از منوی استارت پیداش کن).`r`n`r`nسپر بسته بشه؟"
    $opt = [System.Windows.Forms.MessageBoxOptions]::RtlReading -bor [System.Windows.Forms.MessageBoxOptions]::RightAlign
    $ans = [System.Windows.Forms.MessageBox]::Show($msg, 'Claude VPN Guard', 'YesNo', 'Information', 'Button2', $opt)
    if ($ans -ne 'Yes') { return }
    try { [System.IO.File]::WriteAllText($ClosedFlag, (Get-Date).ToString('o')) } catch { }
    $tray.Visible = $false; [System.Windows.Forms.Application]::Exit()
})
$tray.ContextMenuStrip = $menu
$tray.add_DoubleClick({ Show-LogWindow })

# ---------- "change allowed IP" window ----------
$AllowedFile = Join-Path $Dir 'allowed-exit-ips.txt'
$FontName = if ($families -contains 'Vazirmatn') { 'Vazirmatn' } else { 'Segoe UI' }
$FontBold = if ($families -contains 'Vazirmatn Medium') { 'Vazirmatn Medium' } elseif ($FontName -eq 'Segoe UI') { 'Segoe UI Semibold' } else { $FontName }

function Test-IPv4([string]$x) {
    $t = $null
    return ($x -match '^\d{1,3}(\.\d{1,3}){3}$') -and [System.Net.IPAddress]::TryParse($x, [ref]$t)
}
function New-FlatButton($text, $w, $back, $fore, $border) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.Size = New-Object System.Drawing.Size((S $w), (S 34))
    $b.FlatStyle = 'Flat'; $b.BackColor = $back; $b.ForeColor = $fore; $b.RightToLeft = 'Yes'
    $b.FlatAppearance.BorderColor = $border; $b.FlatAppearance.BorderSize = 1
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $b
}
# Note: with RightToLeft = Yes, Windows mirrors TextAlign, so '...Left' shows the text on the RIGHT.
function New-RtlLabel($text, $font, $color) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.Font = $font; $l.ForeColor = $color; $l.RightToLeft = 'Yes'; $l.AutoSize = $false
    return $l
}
function Get-WindowColors($dark) {
    $r = New-Object GuardMenuRenderer $dark
    return @{
        R = $r
        Accent     = if ($dark) { [System.Drawing.Color]::FromArgb(76, 194, 255) } else { [System.Drawing.Color]::FromArgb(0, 95, 184) }
        AccentFore = if ($dark) { [System.Drawing.Color]::Black } else { [System.Drawing.Color]::White }
        Box        = if ($dark) { [System.Drawing.Color]::FromArgb(31, 31, 31) } else { [System.Drawing.Color]::White }
        Btn        = if ($dark) { [System.Drawing.Color]::FromArgb(55, 55, 55) } else { [System.Drawing.Color]::FromArgb(251, 251, 251) }
        Card       = if ($dark) { [System.Drawing.Color]::FromArgb(52, 52, 52) } else { [System.Drawing.Color]::FromArgb(240, 240, 240) }
        Err        = if ($dark) { [System.Drawing.Color]::FromArgb(248, 113, 113) } else { [System.Drawing.Color]::FromArgb(185, 28, 28) }
    }
}
# Window frame stays normal (title on the left, close button on the right, like every Windows
# window); everything INSIDE is laid out right-to-left by hand, at the real DPI.
function New-GuardForm($title, $w, $h, $dark, $c) {
    $f = New-Object System.Windows.Forms.Form
    $f.AutoScaleMode = 'None'
    $f.Text = $title; $f.ClientSize = New-Object System.Drawing.Size((S $w), (S $h))
    $f.StartPosition = 'CenterScreen'; $f.RightToLeft = 'No'
    $f.BackColor = $c.R.Back; $f.ForeColor = $c.R.Fore; $f.Font = New-Object System.Drawing.Font($FontName, 9.5)
    $f.Icon = $Icons['ok'].Icon
    $f.Tag = $dark
    $f.add_HandleCreated({ param($sender, $e) [GuardMenuRenderer]::DarkTitleBar($sender.Handle, [bool]$sender.Tag) })
    return $f
}

# ---------- "change allowed IP" window ----------
function New-IPDialog($status) {
    $dark = Test-DarkTheme; $c = Get-WindowColors $dark; $r = $c.R
    $W = 380
    $f = New-GuardForm 'Claude VPN Guard' $W 236 $dark $c
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.TopMost = $true
    $script:D = @{ Status = $status; Form = $f }
    $inner = $W - 40

    $title = New-RtlLabel 'IP مجاز برای Claude' (New-Object System.Drawing.Font($FontBold, 12)) $r.Fore
    $title.SetBounds((S 20), (S 14), (S $inner), (S 30)); $title.TextAlign = 'MiddleLeft'
    $hint = New-RtlLabel 'Claude فقط با این IP کار می‌کنه. برای چند IP، با کاما جدا کن.' (New-Object System.Drawing.Font($FontName, 8.75)) $r.Sub
    $hint.SetBounds((S 20), (S 46), (S $inner), (S 24)); $hint.TextAlign = 'MiddleLeft'

    $box = New-Object System.Windows.Forms.TextBox
    $box.RightToLeft = 'No'; $box.Font = New-Object System.Drawing.Font('Consolas', 11.5)
    $box.BorderStyle = 'FixedSingle'; $box.BackColor = $c.Box; $box.ForeColor = $r.Fore
    $box.SetBounds((S 20), (S 78), (S $inner), (S 30))
    $box.Text = if ($status.Allowed) { @($status.Allowed) -join ', ' } else { '' }

    $curIP = if ($status.ExitIP) { $status.ExitIP } else { 'نامعلوم (VPN وصل نیست)' }
    $cur = New-RtlLabel "IP فعلی: $curIP" (New-Object System.Drawing.Font($FontName, 8.75)) $r.Sub
    $cur.SetBounds((S 20), (S 116), (S $inner), (S 24)); $cur.TextAlign = 'MiddleLeft'
    $err = New-RtlLabel '' (New-Object System.Drawing.Font($FontName, 8.75)) $c.Err
    $err.SetBounds((S 20), (S 142), (S $inner), (S 24)); $err.TextAlign = 'MiddleLeft'

    # buttons, right to left: Save | Use current IP | Cancel
    $save   = New-FlatButton 'ذخیره' 100 $c.Accent $c.AccentFore $c.Accent
    $useCur = New-FlatButton 'همین IP فعلی' 124 $c.Btn $r.Fore $r.Border
    $cancel = New-FlatButton 'انصراف' 92 $c.Btn $r.Fore $r.Border
    $x = $W - 20; $y = S 184
    foreach ($b in $save, $useCur, $cancel) { $x -= $b.Width / $Scale; $b.Location = New-Object System.Drawing.Point((S $x), $y); $x -= 8 }
    $useCur.Enabled = [bool]$status.ExitIP
    $script:D.Box = $box; $script:D.Err = $err
    $useCur.add_Click({ $script:D.Box.Text = $script:D.Status.ExitIP; [void]$script:D.Box.Focus() })
    $cancel.add_Click({ $script:D.Form.Close() })
    $save.add_Click({
        $box = $script:D.Box; $err = $script:D.Err
        $list = @($box.Text -split '[,;،\s]+' | Where-Object { $_ })
        $bad = @($list | Where-Object { -not (Test-IPv4 $_) })
        if ($list.Count -eq 0) { $err.Text = 'حداقل یه IP بنویس.'; return }
        if ($bad.Count -gt 0)  { $err.Text = "این IP درست نیست: $($bad[0])"; return }
        try { [System.IO.File]::WriteAllLines($AllowedFile, [string[]]$list) }
        catch { $err.Text = 'ذخیره نشد (دسترسی به فایل نیست).'; return }
        try { [System.IO.File]::WriteAllText($CheckFlag, '1') } catch { }
        try { [System.IO.File]::AppendAllText($EventsFile, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "  IP مجاز عوض شد (از منوی آیکون): $($list -join '، ')`r`n")) } catch { }
        Show-Toast 'IP مجاز ذخیره شد' ($list -join '، ') 'Info'
        $script:D.Form.Close()
    })
    $f.AcceptButton = $save; $f.CancelButton = $cancel
    $f.Controls.AddRange(@($title, $hint, $box, $cur, $err, $save, $useCur, $cancel))
    $f.add_Shown({ $script:D.Box.SelectAll(); [void]$script:D.Box.Focus() })
    return $f
}
function Show-ChangeIPDialog {
    if ($script:ipDialog -and -not $script:ipDialog.IsDisposed) { $script:ipDialog.Activate(); return }
    $script:ipDialog = New-IPDialog (Get-GuardStatus)
    $script:ipDialog.Show()
    $script:ipDialog.Activate()
}

# ---------- "full check" window: every protection layer, checked right now by the guard ----------
$FullFile = Join-Path $Dir 'fullcheck.json'
$FullFlag = Join-Path $Dir 'full-check.flag'

# fullcheck.json -> rows (State: ok | warn | fail | off), Persian text
function Get-FullCheckRows($r) {
    $rows = New-Object System.Collections.ArrayList
    function Add-Row($state, $title, $detail) { [void]$rows.Add(@{ State = $state; Title = $title; Detail = $detail }) }
    $allowed = @($r.allowed)
    $allowedTxt = if ($allowed.Count) { $allowed -join '، ' } else { 'تنظیم نشده' }

    # 1) guard
    if ($r.admin) { Add-Row 'ok' 'نگهبان' 'روشنه و هر ۰٫۱ ثانیه شبکه رو نگاه می‌کنه.' }
    else { Add-Row 'warn' 'نگهبان' 'روشنه، ولی بدون دسترسی مدیر کار می‌کنه و دیوار فایروال رو نمی‌تونه به‌روز کنه.' }

    # 2) VPN
    if ($r.vpn) {
        # Happ "Mixed" = TUN tunnel and system proxy at the same time
        $how = if ($r.proxyOn -and $r.tunnel) { "حالت ترکیبی: هم تونل TUN ($($r.route)) و هم پراکسی $($r.proxy)" }
               elseif ($r.tunnel) { "از راه تونل TUN ($($r.route))" }
               elseif ($r.proxyOn) { "فقط از راه پراکسی $($r.proxy)" } else { '' }
        Add-Row 'ok' 'VPN' "وصله · $how"
    } else { Add-Row 'fail' 'VPN' 'وصل نیست. تا وصل نشه، Claude مسدود می‌مونه.' }

    # 3) exit IP from 4 separate services
    $svc = @($r.services); $ans = @($svc | Where-Object { $_.ip })
    $bad = @($ans | Where-Object { $allowed -notcontains $_.ip } | ForEach-Object { $_.ip } | Sort-Object -Unique)
    $ipsSeen = @($ans | ForEach-Object { $_.ip } | Sort-Object -Unique)
    if (-not $r.vpn) { Add-Row 'off' 'IP خود VPN' 'چک نشد، چون VPN وصل نیست.' }
    elseif ($ans.Count -eq 0) { Add-Row 'warn' 'IP خود VPN' 'هیچ‌کدوم از ۴ سرویس جواب ندادن. VPN احتمالاً گیر کرده.' }
    elseif ($bad.Count) { Add-Row 'fail' 'IP خود VPN' "IP خود VPN عوض شده: $($bad -join '، ') · مجاز: $allowedTxt" }
    else { Add-Row 'ok' 'IP خود VPN' "$($ans.Count) سرویس جدا از هم، همه همین IP رو دیدن: $($ipsSeen -join '، ')" }

    # 4) what Claude's own servers see
    $cl = @($r.claude); $clAns = @($cl | Where-Object { $_.ip })
    $clBad = @($clAns | Where-Object { $allowed -notcontains $_.ip } | ForEach-Object { $_.ip } | Sort-Object -Unique)
    if (-not $r.vpn) { Add-Row 'off' 'IP ای که سرور Claude می‌بینه' 'چک نشد، چون VPN وصل نیست.' }
    elseif (-not $r.claudeAsked) { Add-Row 'off' 'IP ای که سرور Claude می‌بینه' 'عمداً پرسیده نشد، چون IP خود VPN درست نبود (Claude نباید IP دیگه‌ای ببینه).' }
    elseif ($clAns.Count -eq 0) { Add-Row 'warn' 'IP ای که سرور Claude می‌بینه' 'سرورهای Claude جواب ندادن.' }
    elseif ($clBad.Count) { Add-Row 'fail' 'IP ای که سرور Claude می‌بینه' "سرور Claude یه IP دیگه می‌بینه: $($clBad -join '، ')" }
    else { Add-Row 'ok' 'IP ای که سرور Claude می‌بینه' "خود سرورهای Claude هم همین رو می‌بینن: $(@($clAns | ForEach-Object { $_.ip } | Sort-Object -Unique) -join '، ')" }

    # 5) country (Claude's answer first, otherwise Cloudflare's)
    $loc = @($clAns | Where-Object { $_.loc } | ForEach-Object { $_.loc })[0]
    if (-not $loc -and $r.country -and $r.claudeAsked) { $loc = $r.country }
    if ($loc) { Add-Row 'ok' 'کشور' "Claude تو رو در $(Get-CountryName $loc) می‌بینه ($loc)." }
    elseif ($r.country) { Add-Row 'off' 'کشور' "این IP مال کشور $(Get-CountryName $r.country) است. ولی Claude نمی‌بینه‌ش، چون مسدوده." }
    elseif ($r.vpn) { Add-Row 'off' 'کشور' 'معلوم نشد (سرور جواب نداد).' }
    else { Add-Row 'off' 'کشور' 'چک نشد، چون VPN وصل نیست.' }

    # 6) firewall wall
    if ($r.fwPrograms -gt 0 -and $r.fwSites) { Add-Row 'ok' 'دیوار فایروال' "روشنه · Claude بیرون از VPN هیچ راهی به اینترنت نداره ($($r.fwPrograms + 1) قانون)." }
    elseif ($r.fwPrograms -gt 0 -or $r.fwSites) { Add-Row 'warn' 'دیوار فایروال' 'ناقصه. نگهبان چند ثانیه‌ی دیگه خودش درستش می‌کنه؛ دوباره بررسی کن.' }
    else { Add-Row 'fail' 'دیوار فایروال' 'خاموشه! برنامه رو دوباره نصب کن.' }

    # 7) DNS
    if ($r.dns -gt 0) { Add-Row 'ok' 'DNS امن' 'اسم سایت‌های Claude فقط از داخل VPN پرسیده میشه، نه از اینترنت ایران.' }
    else { Add-Row 'warn' 'DNS امن' 'فعال نیست. نگهبان خودش دوباره فعالش می‌کنه؛ اگه موند، برنامه رو دوباره نصب کن.' }

    # 8) IPv6
    if (-not $r.ipv6) { Add-Row 'ok' 'IPv6' 'کارت شبکه‌ات IPv6 نداره، پس از این راه نشتی نیست.' }
    elseif ($r.fwPrograms -gt 0) { Add-Row 'ok' 'IPv6' 'کارت شبکه IPv6 داره، ولی دیوار فایروال راهش رو به Claude بسته.' }
    else { Add-Row 'warn' 'IPv6' 'کارت شبکه IPv6 داره و دیوار فایروال روشن نیست.' }

    # 9) Claude itself
    if ($r.allowedNow) { Add-Row 'ok' 'Claude' $(if ($r.claudeRunning) { 'بازه و آزاده.' } else { 'آزاده (الان بسته‌ست).' }) }
    else { Add-Row 'warn' 'Claude' 'مسدوده تا VPN با IP مجاز برگرده. این یعنی نگهبان درست کار کرده.' }
    return ,$rows
}
function Get-FullCheckSummary($r, $rows) {
    $fail = @($rows | Where-Object { $_.State -eq 'fail' }).Count
    $warn = @($rows | Where-Object { $_.State -eq 'warn' }).Count
    if ($r.netChanged) { return @{ State = 'warn'; Title = 'شبکه وسط بررسی عوض شد'; Detail = 'یه بار دیگه «بررسی دوباره» رو بزن.' } }
    if ($fail) { return @{ State = 'fail'; Title = 'یه مشکل پیدا شد'; Detail = 'تا درست نشه، نگهبان Claude رو مسدود نگه می‌داره. ردیف قرمز رو ببین.' } }
    if ($warn) { return @{ State = 'warn'; Title = 'چند نکته هست'; Detail = 'ردیف‌های نارنجی رو ببین. تا وقتی IP درست نباشه، Claude مسدود می‌مونه.' } }
    $loc = @(@($r.claude) | Where-Object { $_.loc } | ForEach-Object { $_.loc })[0]; if (-not $loc) { $loc = $r.country }
    $where = if ($loc) { " و از $(Get-CountryName $loc)" } else { '' }
    return @{ State = 'ok'; Title = 'همه‌چیز درسته'; Detail = "Claude فقط با IP مجاز$where وصل میشه و هیچ راه فرعی‌ای باز نیست." }
}
function New-StatusImage($state, $colors, $px) {
    $n = S $px; $b = New-Object System.Drawing.Bitmap $n, $n
    $g = [System.Drawing.Graphics]::FromImage($b); $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.FillEllipse((New-Object System.Drawing.SolidBrush $colors[$state]), 1, 1, $n - 3, $n - 3)
    $sf = New-Object System.Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $rect = New-Object System.Drawing.RectangleF 0, 0, $n, $n
    $white = [System.Drawing.Brushes]::White
    switch ($state) {
        'ok'   { $g.DrawString([string][char]0xE73E, (New-Object System.Drawing.Font($GlyphFont, [float]($n * 0.42), [System.Drawing.GraphicsUnit]::Pixel)), $white, $rect, $sf) }
        'fail' { $g.DrawString([string][char]0xE711, (New-Object System.Drawing.Font($GlyphFont, [float]($n * 0.38), [System.Drawing.GraphicsUnit]::Pixel)), $white, $rect, $sf) }
        'warn' { $g.DrawString('!', (New-Object System.Drawing.Font('Segoe UI', [float]($n * 0.55), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)), $white, $rect, $sf) }
        default { $g.FillRectangle($white, [int]($n * 0.3), [int]($n * 0.46), [int]($n * 0.4), [Math]::Max(2, [int]($n * 0.09))) }
    }
    $g.Dispose(); return $b
}
function Get-StateColors($dark, $r) {
    return @{
        ok   = if ($dark) { [System.Drawing.Color]::FromArgb(34, 197, 94) }  else { [System.Drawing.Color]::FromArgb(22, 163, 74) }
        warn = if ($dark) { [System.Drawing.Color]::FromArgb(249, 115, 22) } else { [System.Drawing.Color]::FromArgb(234, 88, 12) }
        fail = if ($dark) { [System.Drawing.Color]::FromArgb(239, 68, 68) }  else { [System.Drawing.Color]::FromArgb(220, 38, 38) }
        off  = if ($dark) { [System.Drawing.Color]::FromArgb(110, 110, 110) } else { [System.Drawing.Color]::FromArgb(163, 163, 163) }
    }
}
function New-FullCheckWindow {
    $dark = Test-DarkTheme; $c = Get-WindowColors $dark; $r = $c.R
    $W = 500
    $f = New-GuardForm 'بررسی کامل — Claude VPN Guard' $W 700 $dark $c
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $true
    $script:FC = @{ Form = $f; C = $c; Dark = $dark; States = (Get-StateColors $dark $r); Requested = [DateTime]::MinValue; Data = $null; Rows = $null }

    # header
    $head = New-Object System.Windows.Forms.Panel; $head.Dock = 'Top'; $head.Height = S 66; $head.BackColor = $r.Back
    $head.Padding = New-Object System.Windows.Forms.Padding((S 18), (S 10), (S 18), 0)
    $t1 = New-RtlLabel 'بررسی کامل' (New-Object System.Drawing.Font($FontBold, 15)) $r.Fore
    $t1.Dock = 'Top'; $t1.Height = S 32; $t1.TextAlign = 'MiddleLeft'
    $t2 = New-RtlLabel 'همه‌ی لایه‌های محافظت، همین الان' (New-Object System.Drawing.Font($FontName, 8.75)) $r.Sub
    $t2.Dock = 'Top'; $t2.Height = S 22; $t2.TextAlign = 'MiddleLeft'
    $head.Controls.Add($t2); $head.Controls.Add($t1)
    $script:FC.Time = $t2

    # summary banner
    $banWrap = New-Object System.Windows.Forms.Panel; $banWrap.Dock = 'Top'; $banWrap.Height = S 82; $banWrap.BackColor = $r.Back
    $banWrap.Padding = New-Object System.Windows.Forms.Padding((S 18), (S 6), (S 18), (S 8))
    $ban = New-Object System.Windows.Forms.Panel; $ban.Dock = 'Fill'; $ban.BackColor = $c.Card
    $ban.Padding = New-Object System.Windows.Forms.Padding((S 12), (S 8), (S 10), (S 8))
    $banPic = New-Object System.Windows.Forms.PictureBox; $banPic.Dock = 'Right'; $banPic.Width = S 46; $banPic.SizeMode = 'CenterImage'; $banPic.BackColor = $c.Card
    $banText = New-Object System.Windows.Forms.Panel; $banText.Dock = 'Fill'; $banText.BackColor = $c.Card
    $banT = New-RtlLabel '' (New-Object System.Drawing.Font($FontBold, 11.5)) $r.Fore
    $banT.Dock = 'Top'; $banT.Height = S 28; $banT.TextAlign = 'MiddleLeft'; $banT.BackColor = $c.Card
    $banD = New-RtlLabel '' (New-Object System.Drawing.Font($FontName, 8.75)) $r.Sub
    $banD.Dock = 'Fill'; $banD.TextAlign = 'TopLeft'; $banD.BackColor = $c.Card
    $banText.Controls.Add($banD); $banText.Controls.Add($banT)
    $ban.Controls.Add($banText); $ban.Controls.Add($banPic)
    $banWrap.Controls.Add($ban)
    $script:FC.BanPic = $banPic; $script:FC.BanT = $banT; $script:FC.BanD = $banD

    # rows
    $list = New-Object System.Windows.Forms.Panel; $list.Dock = 'Fill'; $list.BackColor = $r.Back
    $list.Padding = New-Object System.Windows.Forms.Padding((S 18), 0, (S 18), 0); $list.AutoScroll = $true
    $script:FC.List = $list

    # bottom buttons: Close | Check again | Copy
    $line = New-Object System.Windows.Forms.Panel; $line.Dock = 'Bottom'; $line.Height = [Math]::Max(1, (S 1)); $line.BackColor = $r.Line
    $bottom = New-Object System.Windows.Forms.FlowLayoutPanel; $bottom.Dock = 'Bottom'; $bottom.Height = S 58
    $bottom.FlowDirection = 'RightToLeft'; $bottom.WrapContents = $false; $bottom.BackColor = $r.Back
    $bottom.Padding = New-Object System.Windows.Forms.Padding((S 12), (S 12), (S 14), (S 10))
    $close = New-FlatButton 'بستن' 96 $c.Accent $c.AccentFore $c.Accent
    $again = New-FlatButton 'بررسی دوباره' 120 $c.Btn $r.Fore $r.Border
    $copy  = New-FlatButton 'کپی گزارش' 108 $c.Btn $r.Fore $r.Border
    foreach ($b in $close, $again, $copy) { $b.Margin = New-Object System.Windows.Forms.Padding((S 4), 0, (S 4), 0) }
    $close.add_Click({ $script:FC.Form.Close() })
    $again.add_Click({ Start-FullCheck })
    $copy.add_Click({ Copy-FullCheck })
    $bottom.Controls.AddRange(@($close, $again, $copy))
    $script:FC.Again = $again; $script:FC.Copy = $copy
    $f.CancelButton = $close

    $f.Controls.Add($list); $f.Controls.Add($line); $f.Controls.Add($bottom); $f.Controls.Add($banWrap); $f.Controls.Add($head)
    $tm = New-Object System.Windows.Forms.Timer; $tm.Interval = 300; $tm.add_Tick({ Watch-FullCheck }); $script:FC.Timer = $tm
    $f.add_Shown({ Start-FullCheck; $script:FC.Timer.Start() })
    $f.add_FormClosed({ $script:FC.Timer.Stop(); $script:FC.Timer.Dispose() })
    return $f
}
function Set-FullBanner($state, $title, $detail) {
    $F = $script:FC
    $F.BanPic.Image = New-StatusImage $state $F.States 34
    $F.BanT.Text = $title; $F.BanT.ForeColor = if ($state -eq 'off') { $F.C.R.Fore } else { $F.States[$state] }
    $F.BanD.Text = $detail
}
function Start-FullCheck {
    $F = $script:FC
    $F.List.Controls.Clear(); $F.Data = $null; $F.Rows = $null
    $F.Again.Enabled = $false; $F.Copy.Enabled = $false
    $F.Time.Text = 'همه‌ی لایه‌های محافظت، همین الان'
    if ((Get-GuardStatus).State -eq 'off') {
        Set-FullBanner 'fail' 'نگهبان روشن نیست' 'Claude محافظت نمیشه. کامپیوتر رو ری‌استارت کن.'
        $F.Again.Enabled = $true; $F.Requested = [DateTime]::MinValue; return
    }
    Set-FullBanner 'off' 'در حال بررسی…' 'چند ثانیه صبر کن. نگهبان داره همه‌چیز رو از داخل VPN چک می‌کنه.'
    $F.Requested = Get-Date
    try { [System.IO.File]::WriteAllText($FullFlag, '1') } catch { }
}
function Watch-FullCheck {
    $F = $script:FC; if ($F.Requested -eq [DateTime]::MinValue) { return }
    $fresh = $false
    try { $fresh = (Test-Path $FullFile) -and ((Get-Item $FullFile).LastWriteTime -gt $F.Requested.AddMilliseconds(-200)) } catch { }
    if ($fresh) {
        $F.Requested = [DateTime]::MinValue
        try { $data = [System.IO.File]::ReadAllText($FullFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $data = $null }
        if ($data) { Show-FullCheckResult $data } else { Set-FullBanner 'warn' 'نتیجه خونده نشد' 'یه بار دیگه «بررسی دوباره» رو بزن.' }
        $F.Again.Enabled = $true
    } elseif (((Get-Date) - $F.Requested).TotalSeconds -gt 25) {
        $F.Requested = [DateTime]::MinValue
        Set-FullBanner 'warn' 'نگهبان جواب نداد' 'یه بار دیگه امتحان کن. اگه درست نشد، کامپیوتر رو ری‌استارت کن.'
        $F.Again.Enabled = $true
    }
}
function Show-FullCheckResult($data) {
    $F = $script:FC; $c = $F.C; $r = $c.R
    $rows = Get-FullCheckRows $data; $sum = Get-FullCheckSummary $data $rows
    $F.Data = $data; $F.Rows = $rows; $F.Sum = $sum
    try { $F.Time.Text = "بررسی شده در ساعت $(([DateTime]::Parse($data.time)).ToString('HH:mm:ss'))" } catch { }
    Set-FullBanner $sum.State $sum.Title $sum.Detail
    $F.List.SuspendLayout(); $F.List.Controls.Clear()
    $fontT = New-Object System.Drawing.Font($FontBold, 9.5); $fontD = New-Object System.Drawing.Font($FontName, 8.5)
    for ($i = $rows.Count - 1; $i -ge 0; $i--) {   # Dock=Top: last added sits on top
        $row = $rows[$i]
        $p = New-Object System.Windows.Forms.Panel; $p.Dock = 'Top'; $p.Height = S 50; $p.BackColor = $r.Back
        $pic = New-Object System.Windows.Forms.PictureBox; $pic.Dock = 'Right'; $pic.Width = S 36; $pic.SizeMode = 'CenterImage'
        $pic.Image = New-StatusImage $row.State $F.States 22; $pic.BackColor = $r.Back
        $tx = New-Object System.Windows.Forms.Panel; $tx.Dock = 'Fill'; $tx.BackColor = $r.Back; $tx.Padding = New-Object System.Windows.Forms.Padding(0, (S 5), (S 6), 0)
        $lt = New-RtlLabel $row.Title $fontT $r.Fore; $lt.Dock = 'Top'; $lt.Height = S 21; $lt.TextAlign = 'MiddleLeft'
        $ld = New-RtlLabel $row.Detail $fontD $(if ($row.State -eq 'fail') { $F.States.fail } else { $r.Sub }); $ld.Dock = 'Fill'; $ld.TextAlign = 'TopLeft'
        $tx.Controls.Add($ld); $tx.Controls.Add($lt)
        $sep = New-Object System.Windows.Forms.Panel; $sep.Dock = 'Bottom'; $sep.Height = [Math]::Max(1, (S 1)); $sep.BackColor = $r.Line
        $p.Controls.Add($tx); $p.Controls.Add($pic); $p.Controls.Add($sep)
        $F.List.Controls.Add($p)
    }
    $F.List.ResumeLayout(); $F.Copy.Enabled = $true
}
function Get-FullCheckText {
    $F = $script:FC; if (-not $F.Rows) { return '' }
    $mark = @{ ok = '[درست]'; warn = '[نکته]'; fail = '[مشکل]'; off = '[چک نشد]' }
    $lines = @("Claude VPN Guard — بررسی کامل — $(([DateTime]::Parse($F.Data.time)).ToString('yyyy-MM-dd HH:mm:ss'))", "نتیجه: $($F.Sum.Title)", ('-' * 50))
    $lines += @($F.Rows | ForEach-Object { "$($mark[$_.State]) $($_.Title): $($_.Detail)" })
    return ($lines -join "`r`n")
}
function Copy-FullCheck {
    $t = Get-FullCheckText
    if ($t) { [System.Windows.Forms.Clipboard]::SetText($t); $script:FC.Copy.Text = 'کپی شد ✓'
        $ct = New-Object System.Windows.Forms.Timer; $ct.Interval = 1500
        $ct.add_Tick({ param($s, $e) $s.Stop(); $s.Dispose(); if (-not $script:FC.Form.IsDisposed) { $script:FC.Copy.Text = 'کپی گزارش' } }); $ct.Start() }
}
function Show-FullCheckWindow {
    if ($script:FC -and $script:FC.Form -and -not $script:FC.Form.IsDisposed) { $script:FC.Form.Activate(); return }
    $w = New-FullCheckWindow; $w.Show(); $w.Activate()
}

# ---------- report window (events.log, right-to-left, newest first, grouped by day) ----------
function Get-EventKind([string]$m) {
    if ($m -match 'آزاد شد') { 'ok' } elseif ($m -match 'بسته شد') { 'closed' } elseif ($m -match 'مسدود') { 'blocked' }
    elseif ($m -match 'باز موند') { 'kept' } else { 'info' }
}
function Convert-OldEvent([string]$m) {
    # messages written by earlier versions -> the same short wording as now
    $m = $m.Trim()
    $rules = @(
        @('^IP خروجی تأیید شد \((.+?)\)\. Claude آزاده\.$', 'Claude آزاد شد — IP درسته ($1)'),
        @('^(.+?)\. Claude بسته شد \((\d+) برنامه، حداکثر (\d+) میلی‌ثانیه بعد از تغییر\)\..*$', 'Claude بسته شد — $1 ($2 برنامه، در $3 میلی‌ثانیه)'),
        @('^(.+?)\. Claude باز نبود\..*$', 'Claude مسدود شد — $1'),
        @('^IP خروجی اشتباهه: (\S+) \(مجاز: (.+?)\)\. Claude مسدود می‌مونه\.$', 'Claude مسدود موند — IP اشتباهه: $1 (مجاز: $2)'),
        @('^سرور Claude یه IP دیگه می‌بینه: (\S+)\. Claude مسدود می‌مونه\.$', 'Claude مسدود موند — سرور Claude یه IP دیگه می‌بینه: $1'),
        @('^از داخل VPN جوابی نمیاد\. Claude مسدود می‌مونه\.$', 'Claude مسدود موند — VPN جواب نمیده'),
        @('^(.+?)\. Claude مسدود می‌مونه\.$', 'Claude مسدود موند — $1'),
        @('^نگهبان شروع به کار کرد\. IP مجاز: (.+)$', 'نگهبان روشن شد — IP مجاز: $1'),
        @('^Claude مسدود موند — IP اشتباهه: (\S+) \(مجاز: (.+?)\)$', 'Claude مسدود موند — IP خود VPN عوض شده: $1 (مجاز: $2)'),
        @('^(Claude (?:بسته|مسدود) شد) — IP خروجی اشتباهه \((.+?)\)(.*)$', '$1 — IP خود VPN عوض شد ($2)$3')
    )
    foreach ($r in $rules) { if ($m -match $r[0]) { return ($m -replace $r[0], $r[1]) } }
    return $m
}
function Read-Events {
    $lines = @()
    foreach ($f in "$EventsFile.old", $EventsFile) {
        if (Test-Path $f) { try { $lines += [System.IO.File]::ReadAllLines($f, [System.Text.Encoding]::UTF8) } catch { } }
    }
    $items = @(foreach ($l in $lines) {
        if ($l -match '^(\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d)\s+(.+)$') {
            $txt = Convert-OldEvent $Matches[3]
            [pscustomobject]@{ Date = $Matches[1]; Time = $Matches[2]; Text = $txt; Kind = Get-EventKind $txt }
        }
    })
    [array]::Reverse($items); return @($items | Select-Object -First 1000)
}
function New-DotImage([System.Drawing.Color]$c) {
    $n = S 16; $d = S 8; $o = [int](($n - $d) / 2)
    $b = New-Object System.Drawing.Bitmap $n, $n
    $g = [System.Drawing.Graphics]::FromImage($b); $g.SmoothingMode = 'AntiAlias'
    $g.FillEllipse((New-Object System.Drawing.SolidBrush $c), $o, $o, $d, $d); $g.Dispose(); return $b
}
function Get-EventIP([string]$t) {
    if ($t -match 'IP درسته \(([\d.]+)\)' -or $t -match 'IP اشتباهه: ([\d.]+)' -or $t -match 'IP خود VPN عوض شده: ([\d.]+)' -or $t -match 'IP خود VPN عوض شد \(([\d.]+)\)' -or $t -match 'IP دیگه می‌بینه: ([\d.]+)') { return $Matches[1] }
    return $null
}
function Get-DayStats($events, [string]$day) {
    # $events is newest-first; walk oldest-first and count exit-IP changes on that day
    $prev = $null; $changes = 0
    for ($i = $events.Count - 1; $i -ge 0; $i--) {
        $e = $events[$i]; $ip = Get-EventIP $e.Text
        if (-not $ip) { continue }
        if ($e.Date -eq $day -and $prev -and $ip -ne $prev) { $changes++ }
        $prev = $ip
    }
    $t = @($events | Where-Object { $_.Date -eq $day })
    return @{
        Closed  = @($t | Where-Object { $_.Kind -eq 'closed' }).Count
        Changes = $changes
        Kept    = @($t | Where-Object { $_.Kind -eq 'kept' }).Count
        Count   = $t.Count
    }
}
# ip-history.log (written by the guard): "date time<TAB>ip<TAB>country<TAB>ok|wrong"
function Read-History {
    $lines = @()
    $hf = Join-Path $Dir 'ip-history.log'
    foreach ($x in "$hf.old", $hf) { if (Test-Path $x) { try { $lines += [System.IO.File]::ReadAllLines($x, [System.Text.Encoding]::UTF8) } catch { } } }
    foreach ($l in $lines) {
        $p = $l -split "`t"
        if ($p.Count -ge 4 -and $p[0] -match '^(\d{4}-\d\d-\d\d) ') { [pscustomobject]@{ Date = $Matches[1]; IP = $p[1]; Loc = $p[2]; State = $p[3] } }
    }
}
# last 7 days (today included): how many exit IPs and countries, IP changes, Claude closed
function Get-WeekStats($events) {
    $from = (Get-Date).Date.AddDays(-6).ToString('yyyy-MM-dd')
    $prev = $null; $changes = 0; $ips = @{}
    for ($i = $events.Count - 1; $i -ge 0; $i--) {
        $e = $events[$i]; $ip = Get-EventIP $e.Text
        if (-not $ip) { continue }
        if ($e.Date -ge $from) { $ips[$ip] = 1; if ($prev -and $ip -ne $prev) { $changes++ } }
        $prev = $ip
    }
    $locs = New-Object System.Collections.ArrayList
    foreach ($h in @(Read-History | Where-Object { $_.Date -ge $from })) {
        $ips[$h.IP] = 1
        if ($h.Loc -match '^[A-Z]{2}$' -and -not $locs.Contains($h.Loc)) { [void]$locs.Add($h.Loc) }
    }
    $wk = @($events | Where-Object { $_.Date -ge $from })
    return @{
        IPs = $ips.Count; Countries = @($locs); Changes = $changes
        Closed = @($wk | Where-Object { $_.Kind -eq 'closed' }).Count
    }
}
function Get-WeekText($events) {
    $w = Get-WeekStats $events
    $cty = if ($w.Countries.Count) { (@($w.Countries | ForEach-Object { Get-CountryName $_ })) -join '، ' } else { 'هنوز معلوم نیست' }
    return @{ Country = $cty; IPs = "$($w.IPs)"; Changes = "$($w.Changes) بار"; Closed = "$($w.Closed) بار" }
}
function Get-DayName([string]$d) {
    if ($d -eq (Get-Date).ToString('yyyy-MM-dd')) { 'امروز' } elseif ($d -eq (Get-Date).AddDays(-1).ToString('yyyy-MM-dd')) { 'دیروز' } else { $d }
}
function New-StatCard($caption, $color, $c) {
    $p = New-Object System.Windows.Forms.Panel
    $p.Size = New-Object System.Drawing.Size((S 168), (S 66)); $p.BackColor = $c.Card
    $p.Margin = New-Object System.Windows.Forms.Padding((S 5), 0, (S 5), 0)
    $cap = New-RtlLabel $caption (New-Object System.Drawing.Font($FontName, 8.5)) $c.R.Sub
    $cap.Dock = 'Fill'; $cap.TextAlign = 'TopLeft'; $cap.Padding = New-Object System.Windows.Forms.Padding(0, 0, (S 12), 0); $cap.BackColor = $c.Card
    $num = New-RtlLabel '0' (New-Object System.Drawing.Font($FontBold, 16)) $color
    $num.Dock = 'Top'; $num.Height = S 36; $num.TextAlign = 'BottomLeft'; $num.Padding = New-Object System.Windows.Forms.Padding(0, 0, (S 12), 0); $num.BackColor = $c.Card
    $p.Controls.Add($cap); $p.Controls.Add($num)
    $p.Tag = $num
    return $p
}
function Set-LogColumns {
    $l = $script:LogUI.List; if (-not $l -or $l.Columns.Count -ne 2) { return }
    $w = $l.ClientSize.Width - $l.Columns[0].Width - (S 2)
    $w -= [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth + (S 4)
    $l.Columns[1].Width = [Math]::Max((S 200), $w)
}
function Update-LogList([switch]$Force) {
    $L = $script:LogUI; if (-not $L -or $L.Form.IsDisposed) { return }
    $events = Read-Events
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $days = @($today) + @($events | ForEach-Object { $_.Date } | Where-Object { $_ -ne $today } | Select-Object -Unique)
    if ($L.FollowToday) { $L.DayIndex = 0 }
    $L.DayIndex = [Math]::Min([Math]::Max(0, [int]$L.DayIndex), $days.Count - 1)
    $day = $days[$L.DayIndex]; $L.Days = $days; $L.Day = $day
    $sig = "$day|$($events.Count)|$(if ($events) { $events[0].Date + $events[0].Time + $events[0].Text })"
    if (-not $Force -and $sig -eq $L.Sig) { return }; $L.Sig = $sig

    $L.PrevBtn.Enabled = ($L.DayIndex -lt $days.Count - 1); $L.NextBtn.Enabled = ($L.DayIndex -gt 0)
    $lv = $L.List; $lv.BeginUpdate(); $lv.Items.Clear()
    foreach ($e in @($events | Where-Object { $_.Date -eq $day })) {
        $it = New-Object System.Windows.Forms.ListViewItem($e.Time)
        $it.ImageKey = $e.Kind; $it.ToolTipText = $e.Text
        [void]$it.SubItems.Add($e.Text)
        $it.UseItemStyleForSubItems = $false
        $it.SubItems[0].ForeColor = $L.Sub
        $it.SubItems[1].ForeColor = $L.Colors[$e.Kind]
        [void]$lv.Items.Add($it)
    }
    $lv.EndUpdate(); Set-LogColumns
    $st = Get-DayStats $events $day
    $L.Empty.Visible = ($st.Count -eq 0)
    $L.StatsTitle.Text = "آمار $(Get-DayName $day)  ·  $($st.Count) رویداد"
    $L.CardClosed.Tag.Text = "$($st.Closed)"
    $L.CardIP.Tag.Text     = "$($st.Changes)"
    $L.CardKept.Tag.Text   = "$($st.Kept)"
    $wt = Get-WeekText $events
    foreach ($k in 'Country', 'IPs', 'Changes', 'Closed') { $L.Week[$k].Text = $wt[$k] }
}
function New-LogWindow {
    $dark = Test-DarkTheme; $c = Get-WindowColors $dark; $r = $c.R
    $f = New-GuardForm 'گزارش Claude VPN Guard' 680 520 $dark $c
    $f.MinimumSize = New-Object System.Drawing.Size((S 560), (S 380))
    $script:LogUI = @{ Form = $f; Sub = $r.Sub; Sig = '' }
    $script:LogUI.Colors = @{
        ok      = if ($dark) { [System.Drawing.Color]::FromArgb(74, 222, 128) }  else { [System.Drawing.Color]::FromArgb(21, 128, 61) }
        closed  = if ($dark) { [System.Drawing.Color]::FromArgb(248, 113, 113) } else { [System.Drawing.Color]::FromArgb(185, 28, 28) }
        blocked = if ($dark) { [System.Drawing.Color]::FromArgb(251, 146, 60) }  else { [System.Drawing.Color]::FromArgb(194, 65, 12) }
        kept    = if ($dark) { [System.Drawing.Color]::FromArgb(250, 204, 21) }  else { [System.Drawing.Color]::FromArgb(161, 98, 7) }
        info    = $r.Fore
    }
    $blue = if ($dark) { [System.Drawing.Color]::FromArgb(96, 165, 250) } else { [System.Drawing.Color]::FromArgb(37, 99, 235) }
    $imgs = New-Object System.Windows.Forms.ImageList; $imgs.ImageSize = New-Object System.Drawing.Size((S 16), (S 16)); $imgs.ColorDepth = 'Depth32Bit'
    foreach ($k in 'ok', 'closed', 'blocked', 'kept') { $imgs.Images.Add($k, (New-DotImage $script:LogUI.Colors[$k])) }
    $imgs.Images.Add('info', (New-DotImage $blue))

    # --- top: title + "today" + stat cards, all on the right ---
    $top = New-Object System.Windows.Forms.Panel; $top.Dock = 'Top'; $top.Height = S 150; $top.BackColor = $r.Back
    $top.Padding = New-Object System.Windows.Forms.Padding((S 14), (S 10), (S 14), (S 10))
    $title = New-RtlLabel 'گزارش' (New-Object System.Drawing.Font($FontBold, 15)) $r.Fore
    $title.Dock = 'Fill'; $title.TextAlign = 'MiddleLeft'
    # day navigation: [روز قبل] [روز بعد] on the left of the title row
    $prevBtn = New-FlatButton 'روز قبل' 84 $c.Btn $r.Fore $r.Border
    $nextBtn = New-FlatButton 'روز بعد' 84 $c.Btn $r.Fore $r.Border
    foreach ($bb in $prevBtn, $nextBtn) { $bb.Dock = 'Left'; $bb.Font = New-Object System.Drawing.Font($FontName, 8.75) }
    $prevBtn.add_Click({ $L = $script:LogUI; if ($L.DayIndex -lt $L.Days.Count - 1) { $L.DayIndex++; $L.FollowToday = $false; Update-LogList -Force } })
    $nextBtn.add_Click({ $L = $script:LogUI; if ($L.DayIndex -gt 0) { $L.DayIndex--; $L.FollowToday = ($L.DayIndex -eq 0); Update-LogList -Force } })
    $gap = New-Object System.Windows.Forms.Panel; $gap.Dock = 'Left'; $gap.Width = S 6; $gap.BackColor = $r.Back
    $navWrap = New-Object System.Windows.Forms.Panel; $navWrap.Dock = 'Left'; $navWrap.Width = S 180; $navWrap.BackColor = $r.Back
    $navWrap.Padding = New-Object System.Windows.Forms.Padding(0, (S 3), 0, (S 3))
    $navWrap.Controls.Add($nextBtn); $navWrap.Controls.Add($gap); $navWrap.Controls.Add($prevBtn)   # prev on the far left
    $titleRow = New-Object System.Windows.Forms.Panel; $titleRow.Dock = 'Top'; $titleRow.Height = S 40; $titleRow.BackColor = $r.Back
    $titleRow.Controls.Add($title); $titleRow.Controls.Add($navWrap)
    $script:LogUI.PrevBtn = $prevBtn; $script:LogUI.NextBtn = $nextBtn; $script:LogUI.FollowToday = $true; $script:LogUI.DayIndex = 0
    $sub = New-RtlLabel 'آمار امروز' (New-Object System.Drawing.Font($FontName, 8.75)) $r.Sub
    $sub.Dock = 'Top'; $sub.Height = S 26; $sub.TextAlign = 'MiddleLeft'
    $cards = New-Object System.Windows.Forms.FlowLayoutPanel
    $cards.Dock = 'Fill'; $cards.FlowDirection = 'RightToLeft'; $cards.WrapContents = $false; $cards.BackColor = $r.Back
    $cardClosed = New-StatCard 'بار Claude بسته شد' $script:LogUI.Colors.closed $c
    $cardIP     = New-StatCard 'بار IP خود VPN عوض شد' $script:LogUI.Colors.blocked $c
    $cardKept   = New-StatCard 'بار اینترنت یا VPN قطع شد و Claude باز موند' $script:LogUI.Colors.kept $c
    $cardKept.Width = S 240
    $cards.Controls.AddRange(@($cardClosed, $cardIP, $cardKept))
    $script:LogUI.CardClosed = $cardClosed; $script:LogUI.CardIP = $cardIP; $script:LogUI.CardKept = $cardKept
    # weekly summary strip under the cards (always the last 7 days, whatever day is shown)
    $weekWrap = New-Object System.Windows.Forms.Panel; $weekWrap.Dock = 'Bottom'; $weekWrap.Height = S 60; $weekWrap.BackColor = $r.Back
    $weekWrap.Padding = New-Object System.Windows.Forms.Padding((S 5), (S 8), (S 5), 0)
    $weekIn = New-Object System.Windows.Forms.FlowLayoutPanel; $weekIn.Dock = 'Fill'; $weekIn.BackColor = $c.Card
    $weekIn.FlowDirection = 'RightToLeft'; $weekIn.WrapContents = $false; $weekIn.Padding = New-Object System.Windows.Forms.Padding((S 6), (S 5), (S 10), 0)
    $wTitle = New-RtlLabel '۷ روز اخیر' (New-Object System.Drawing.Font($FontBold, 9.5)) $r.Fore
    $wTitle.Size = New-Object System.Drawing.Size((S 92), (S 40)); $wTitle.TextAlign = 'MiddleLeft'; $wTitle.BackColor = $c.Card
    $weekIn.Controls.Add($wTitle)
    $script:LogUI.Week = @{}
    foreach ($cell in @(@('Country', 'کشورها', 150), @('IPs', 'تعداد IP', 80), @('Changes', 'تغییر IP خود VPN', 130), @('Closed', 'بسته شدن Claude', 120))) {
        $p = New-Object System.Windows.Forms.Panel; $p.Size = New-Object System.Drawing.Size((S $cell[2]), (S 40)); $p.BackColor = $c.Card
        $p.Margin = New-Object System.Windows.Forms.Padding((S 4), 0, (S 4), 0)
        $v = New-RtlLabel '' (New-Object System.Drawing.Font($FontBold, 9.5)) $r.Fore; $v.Dock = 'Fill'; $v.TextAlign = 'TopLeft'; $v.BackColor = $c.Card
        $cap = New-RtlLabel $cell[1] (New-Object System.Drawing.Font($FontName, 8)) $r.Sub; $cap.Dock = 'Top'; $cap.Height = S 19; $cap.TextAlign = 'MiddleLeft'; $cap.BackColor = $c.Card
        $p.Controls.Add($v); $p.Controls.Add($cap)
        $weekIn.Controls.Add($p); $script:LogUI.Week[$cell[0]] = $v
    }
    $weekWrap.Controls.Add($weekIn)
    $top.Height = S 210
    $top.Controls.Add($cards); $top.Controls.Add($weekWrap); $top.Controls.Add($sub); $top.Controls.Add($titleRow)   # last added = top-most
    $script:LogUI.StatsTitle = $sub
    $line = New-Object System.Windows.Forms.Panel; $line.Dock = 'Top'; $line.Height = [Math]::Max(1, (S 1)); $line.BackColor = $r.Line

    # --- list ---
    $lv = New-Object System.Windows.Forms.ListView
    $lv.Dock = 'Fill'; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.HeaderStyle = 'None'
    $lv.BorderStyle = 'None'; $lv.ShowGroups = $false; $lv.SmallImageList = $imgs; $lv.ShowItemToolTips = $true
    $lv.RightToLeft = 'Yes'; $lv.RightToLeftLayout = $true
    $lv.BackColor = $r.Back; $lv.ForeColor = $r.Fore; $lv.Font = New-Object System.Drawing.Font($FontName, 9.5)
    [void]$lv.Columns.Add('زمان', (S 96))
    [void]$lv.Columns.Add('رویداد', (S 540))
    $lv.add_Resize({ Set-LogColumns })
    $script:LogUI.List = $lv
    $empty = New-RtlLabel 'برای این روز رویدادی ثبت نشده.' (New-Object System.Drawing.Font($FontName, 9.5)) $r.Sub
    $empty.Dock = 'Top'; $empty.Height = S 40; $empty.TextAlign = 'MiddleCenter'; $empty.BackColor = $r.Back; $empty.Visible = $false
    $script:LogUI.Empty = $empty

    # --- bottom: buttons on the right (Close | Copy | Save this day), help on the left ---
    $bottom = New-Object System.Windows.Forms.Panel; $bottom.Dock = 'Bottom'; $bottom.Height = S 58; $bottom.BackColor = $r.Back
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = 'Fill'; $flow.FlowDirection = 'RightToLeft'; $flow.WrapContents = $false
    $flow.Padding = New-Object System.Windows.Forms.Padding((S 12), (S 12), (S 12), (S 10)); $flow.BackColor = $r.Back
    $close = New-FlatButton 'بستن' 96 $c.Accent $c.AccentFore $c.Accent
    $copy  = New-FlatButton 'کپی' 88 $c.Btn $r.Fore $r.Border
    $save  = New-FlatButton 'ذخیره‌ی این روز' 132 $c.Btn $r.Fore $r.Border
    foreach ($b in $close, $copy, $save) { $b.Margin = New-Object System.Windows.Forms.Padding((S 4), 0, (S 4), 0) }
    $close.add_Click({ $script:LogUI.Form.Close() })
    $copy.add_Click({
        $day = $script:LogUI.Day
        $txt = (Read-Events | Where-Object { $_.Date -eq $day } | ForEach-Object { "$($_.Date) $($_.Time)  $($_.Text)" }) -join "`r`n"
        if ($txt) { [System.Windows.Forms.Clipboard]::SetText($txt) }
    })
    $save.add_Click({ Save-DayReport })
    $flow.Controls.AddRange(@($close, $copy, $save))

    $helpWrap = New-Object System.Windows.Forms.Panel; $helpWrap.Dock = 'Left'; $helpWrap.Width = S 120; $helpWrap.BackColor = $r.Back
    $help = New-FlatButton '؟  راهنما' 96 $c.Btn $r.Fore $r.Border
    $help.Location = New-Object System.Drawing.Point((S 12), (S 12))
    $helpWrap.Controls.Add($help)
    $bottom.Controls.Add($flow); $bottom.Controls.Add($helpWrap)
    $line2 = New-Object System.Windows.Forms.Panel; $line2.Dock = 'Bottom'; $line2.Height = [Math]::Max(1, (S 1)); $line2.BackColor = $r.Line
    $f.CancelButton = $close

    # --- help card: shows while the mouse is on "راهنما" (click to keep it open) ---
    $hp = New-HelpPanel $c $script:LogUI.Colors
    $script:LogUI.Help = $hp; $script:LogUI.HelpBtn = $help; $script:LogUI.HelpPinned = $false
    $help.add_MouseEnter({ Show-HelpPanel })
    $help.add_Click({ $script:LogUI.HelpPinned = -not $script:LogUI.HelpPinned; if ($script:LogUI.HelpPinned) { Show-HelpPanel } else { $script:LogUI.Help.Visible = $false } })
    $ht = New-Object System.Windows.Forms.Timer; $ht.Interval = 150
    $ht.add_Tick({
        $L = $script:LogUI; if (-not $L.Help.Visible -or $L.HelpPinned) { return }
        $pt = [System.Windows.Forms.Cursor]::Position
        $inBtn = $L.HelpBtn.RectangleToScreen($L.HelpBtn.ClientRectangle).Contains($pt)
        $inCard = $L.Help.RectangleToScreen($L.Help.ClientRectangle).Contains($pt)
        if (-not $inBtn -and -not $inCard) { $L.Help.Visible = $false }
    })
    $script:LogUI.HelpTimer = $ht

    $f.Controls.Add($lv); $f.Controls.Add($empty); $f.Controls.Add($line2); $f.Controls.Add($bottom); $f.Controls.Add($line); $f.Controls.Add($top)
    $f.Controls.Add($hp); $hp.BringToFront()
    $lt = New-Object System.Windows.Forms.Timer; $lt.Interval = 2000; $lt.add_Tick({ Update-LogList }); $script:LogUI.Timer = $lt
    $f.add_Shown({ Update-LogList; $script:LogUI.Timer.Start(); $script:LogUI.HelpTimer.Start() })
    $f.add_FormClosed({ $script:LogUI.Timer.Stop(); $script:LogUI.Timer.Dispose(); $script:LogUI.HelpTimer.Stop(); $script:LogUI.HelpTimer.Dispose() })
    return $f
}
function New-HelpPanel($c, $colors) {
    $blue = if ($c.R.Back.R -lt 128) { [System.Drawing.Color]::FromArgb(96, 165, 250) } else { [System.Drawing.Color]::FromArgb(37, 99, 235) }
    $p = New-Object System.Windows.Forms.Panel
    $p.Size = New-Object System.Drawing.Size((S 360), (S 262)); $p.BackColor = $c.Card; $p.Visible = $false
    $p.Padding = New-Object System.Windows.Forms.Padding((S 14), (S 10), (S 14), (S 10))
    $p.Anchor = 'Bottom, Left'
    $p.add_Paint({ param($s, $e) $pen = New-Object System.Drawing.Pen($script:LogUI.HelpBorder); $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1); $pen.Dispose() })
    $script:LogUI.HelpBorder = $c.R.Border
    $rows = @(
        @($colors.ok,      'Claude آزاد شد — IP درست بود'),
        @($colors.closed,  'Claude بسته شد (VPN قطع شد یا IP اشتباه بود)'),
        @($colors.blocked, 'Claude مسدود موند (هنوز IP درست نیست)'),
        @($colors.kept,    'اینترنت یا VPN قطع شد، ولی Claude باز موند'),
        @($blue,           'اطلاع: روشن شدن نگهبان، تغییر IP مجاز و...')
    )
    $note = New-RtlLabel "عددهای بالای پنجره، آمار همون روزیه که داری می‌بینی.`r`nبا «روز قبل» و «روز بعد» روزهای دیگه رو ببین.`r`n«ذخیره‌ی این روز» گزارش اون روز رو فایل متنی می‌کنه." (New-Object System.Drawing.Font($FontName, 8.5)) $c.R.Sub
    $note.Dock = 'Fill'; $note.TextAlign = 'TopLeft'; $note.BackColor = $c.Card; $note.Padding = New-Object System.Windows.Forms.Padding(0, (S 6), 0, 0)
    $p.Controls.Add($note)
    for ($i = $rows.Count - 1; $i -ge 0; $i--) {
        $row = New-Object System.Windows.Forms.Panel; $row.Dock = 'Top'; $row.Height = S 28; $row.BackColor = $c.Card
        $lbl = New-RtlLabel $rows[$i][1] (New-Object System.Drawing.Font($FontName, 9)) $c.R.Fore
        $lbl.Dock = 'Fill'; $lbl.TextAlign = 'MiddleLeft'; $lbl.BackColor = $c.Card
        $pic = New-Object System.Windows.Forms.PictureBox; $pic.Dock = 'Right'; $pic.Width = S 22; $pic.SizeMode = 'CenterImage'
        $pic.Image = New-DotImage $rows[$i][0]; $pic.BackColor = $c.Card
        $row.Controls.Add($lbl); $row.Controls.Add($pic)
        $p.Controls.Add($row)
    }
    $title = New-RtlLabel 'راهنمای رنگ‌ها' (New-Object System.Drawing.Font($FontBold, 10.5)) $c.R.Fore
    $title.Dock = 'Top'; $title.Height = S 30; $title.TextAlign = 'MiddleLeft'; $title.BackColor = $c.Card
    $p.Controls.Add($title)
    return $p
}
function Show-HelpPanel {
    $L = $script:LogUI; $hp = $L.Help; $f = $L.Form
    $hp.Location = New-Object System.Drawing.Point((S 12), ($f.ClientSize.Height - (S 58) - $hp.Height - (S 6)))
    $hp.Visible = $true; $hp.BringToFront()
}
function Save-DayReport {
    $L = $script:LogUI; $day = $L.Day
    $all = Read-Events
    $events = @($all | Where-Object { $_.Date -eq $day }); [array]::Reverse($events)   # oldest first
    $st = Get-DayStats $all $day
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Title = 'ذخیره‌ی گزارش این روز'
    $dlg.InitialDirectory = Join-Path $env:USERPROFILE 'Downloads'
    $dlg.FileName = "Claude-VPN-Guard-$day.txt"; $dlg.Filter = 'Text file (*.txt)|*.txt'; $dlg.DefaultExt = 'txt'
    if ($dlg.ShowDialog($L.Form) -ne 'OK') { return }
    $lines = @(
        "گزارش Claude VPN Guard — $day",
        "بسته شدن Claude: $($st.Closed)   |   تغییر IP خود VPN: $($st.Changes)   |   قطعی ولی Claude باز موند: $($st.Kept)   |   همه‌ی رویدادها: $($st.Count)",
        $(($wt = Get-WeekText $all) | Out-Null; "۷ روز اخیر  —  کشورها: $($wt.Country)  |  تعداد IP: $($wt.IPs)  |  تغییر IP خود VPN: $($wt.Changes)  |  بسته شدن Claude: $($wt.Closed)"),
        ('-' * 70)
    ) + @($events | ForEach-Object { "$($_.Time)   $($_.Text)" })
    try {
        [System.IO.File]::WriteAllLines($dlg.FileName, [string[]]$lines, (New-Object System.Text.UTF8Encoding($true)))
        Start-Process notepad.exe -ArgumentList "`"$($dlg.FileName)`""
    } catch { [System.Windows.Forms.MessageBox]::Show($L.Form, 'فایل ذخیره نشد.', 'Claude VPN Guard') | Out-Null }
}
function Show-LogWindow {
    if ($script:LogUI -and $script:LogUI.Form -and -not $script:LogUI.Form.IsDisposed) { $script:LogUI.Form.Activate(); return }
    $w = New-LogWindow; $w.Show(); $w.Activate()
}

$script:last = $null
function Update-Tray {
    $s = Get-GuardStatus
    $title = switch ($s.State) { 'ok' { 'Claude آزاده' } 'blocked' { 'Claude مسدوده' } default { 'نگهبان روشن نیست!' } }
    $reason = if ($s.State -eq 'off') { 'Claude محافظت نمیشه. کامپیوتر رو ری‌استارت کن.' } else { Get-ReasonText $s }
    if ($script:CheckReq) {
        $done = $false
        try { $done = $s.ForcedDone -and ([DateTime]::Parse($s.ForcedDone) -gt $script:CheckReq) } catch { }
        $waitCountry = $s.State -eq 'ok' -and -not $s.Country -and ((Get-Date) - $script:CheckReq).TotalSeconds -lt 6
        if ($done -and -not $waitCountry) {
            $script:CheckReq = $null; $script:CheckDone = Get-Date
            $miCheck.Text = "چک شد ✓  ساعت $((Get-Date).ToString('HH:mm:ss'))"
        } elseif (((Get-Date) - $script:CheckReq).TotalSeconds -gt 12) {
            $script:CheckReq = $null; $script:CheckDone = Get-Date
            $miCheck.Text = 'جوابی نیومد، دوباره بزن'
        }
    }
    $miStatus.Text = $title
    $miStatus.Tag  = $script:Accent[$s.State]
    $miReason.Text = if ($s.State -eq 'off') { 'کامپیوتر رو ری‌استارت کن' } else { Get-ReasonText $s }
    $allowedTxt = if ($s.Allowed) { $s.Allowed -join ', ' } else { '—' }
    $miIP.Text = if ($s.State -eq 'ok' -and $s.ExitIP) {
                     "IP: $($s.ExitIP)"
                 } else { "IP مجاز: $allowedTxt" }
    $showC = ($s.State -eq 'ok' -and [bool]$s.Country); $miCountry.Available = $showC
    if ($showC) { $miCountry.Text = "کشور: $(Get-CountryName $s.Country)" }
    if ($script:CheckReq -and $s.State -ne 'off') {
        $miReason.Text = 'در حال چک کردن IP و کشور…'
        $miIP.Text = 'IP: …'; $miCountry.Text = 'کشور: …'; $miCountry.Available = $true
    }
    $miOpen.Enabled = $s.State -eq 'ok'
    $miCheck.Enabled = $s.State -ne 'off' -and -not $script:CheckReq
    $miFull.Enabled = $s.State -ne 'off'
    $tray.Icon = $Icons[$s.State].Icon
    # tooltip: name on the first line, Persian status on the second (right-to-left mark first)
    # The tooltip does not lay out mixed Persian/English text properly, so the second line is
    # Persian only ("کلاد" instead of "Claude"); the name in English stays on the first line.
    $line2 = switch ($s.State) { 'ok' { 'کلاد آزاده' } 'blocked' { 'کلاد مسدوده' } default { 'نگهبان روشن نیست!' } }
    if ($s.State -eq 'ok' -and $s.Country) { $line2 += " · $(Get-CountryName $s.Country)" }
    $tip = "Claude VPN Guard`n" + $line2
    $tray.Text = if ($tip.Length -gt 63) { $tip.Substring(0, 63) } else { $tip }
    $key = "$($s.State)|$($s.Why)"
    if ($null -ne $script:last -and $key -ne $script:last -and $s.State -ne $script:lastState) {
        Show-Toast $title $reason $(if ($s.State -eq 'ok') { 'Info' } else { 'Warning' })
    }
    $script:last = $key; $script:lastState = $s.State
    return $s
}

if ($Preview) {
    # render the icons and the menu to PNG files (used only to show how it looks)
    New-Item -ItemType Directory -Force $PreviewOut | Out-Null
    foreach ($k in 'ok', 'blocked', 'off') {
        $big = New-Object System.Drawing.Bitmap 128, 128
        $g = [System.Drawing.Graphics]::FromImage($big); $g.Clear([System.Drawing.Color]::FromArgb(32, 32, 32))
        $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($Icons[$k].Bitmap, 8, 8, 112, 112); $g.Dispose()
        $big.Save((Join-Path $PreviewOut "icon-$k.png"))
    }
    $fake = @{
        ok      = @{ State = 'ok'; Why = 'ok'; ExitIP = '203.0.113.10'; Country = 'NL'; Allowed = @('203.0.113.10') }
        blocked = @{ State = 'blocked'; Why = 'novpn'; ExitIP = ''; Allowed = @('203.0.113.10') }
    }
    foreach ($theme in 'light', 'dark') {
        foreach ($k in 'ok', 'blocked') {
            $script:fakeStatus = $fake[$k]
            function Get-GuardStatus { $script:fakeStatus }
            function Test-DarkTheme { $theme -eq 'dark' }
            Set-MenuTheme; [void](Update-Tray)
            $menu.Size = $menu.GetPreferredSize([System.Drawing.Size]::Empty)
            $menu.CreateControl()
            $bmp = New-Object System.Drawing.Bitmap $menu.Width, $menu.Height
            $menu.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $menu.Width, $menu.Height))
            $bmp.Save((Join-Path $PreviewOut "menu-$theme-$k.png"))
        }
        # the "change allowed IP" window (shown far off-screen, then captured)
        $dlg = New-IPDialog @{ State = 'blocked'; Why = 'wrong'; ExitIP = '198.51.100.7'; Allowed = @('203.0.113.10') }
        $dlg.StartPosition = 'Manual'; $dlg.Location = New-Object System.Drawing.Point(-5000, -5000); $dlg.ShowInTaskbar = $false
        $dlg.Show(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.Application]::DoEvents()
        $bmp = New-Object System.Drawing.Bitmap $dlg.Width, $dlg.Height
        $dlg.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $dlg.Width, $dlg.Height))
        $bmp.Save((Join-Path $PreviewOut "dialog-$theme.png")); $dlg.Close()
        $lw = New-LogWindow; $lw.StartPosition = 'Manual'; $lw.Location = New-Object System.Drawing.Point(-5000, -5000); $lw.ShowInTaskbar = $false
        $lw.Show(); Update-LogList; [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 400; [System.Windows.Forms.Application]::DoEvents()
        $bmp = New-Object System.Drawing.Bitmap $lw.Width, $lw.Height
        $lw.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $lw.Width, $lw.Height))
        $bmp.Save((Join-Path $PreviewOut "log-$theme.png"))
        $script:LogUI.HelpPinned = $true; Show-HelpPanel; [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 200; [System.Windows.Forms.Application]::DoEvents()
        $bmp = New-Object System.Drawing.Bitmap $lw.Width, $lw.Height
        $lw.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $lw.Width, $lw.Height))
        $bmp.Save((Join-Path $PreviewOut "log-help-$theme.png"))
        $hp = $script:LogUI.Help; $bmp = New-Object System.Drawing.Bitmap $hp.Width, $hp.Height
        $hp.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $hp.Width, $hp.Height)); $bmp.Save((Join-Path $PreviewOut "help-card-$theme.png")); $lw.Close()
        # the "full check" window, with sample answers (all good, and one with a wrong IP)
        $samples = @{
            good = '{"time":"2026-01-01T12:00:00","admin":true,"vpn":true,"proxyOn":true,"proxy":"127.0.0.1:10809","tunnel":false,"route":"Wi-Fi","allowed":["203.0.113.10"],"services":[{"name":"api.ipify.org","ip":"203.0.113.10"},{"name":"checkip.amazonaws.com","ip":"203.0.113.10"},{"name":"ipv4.icanhazip.com","ip":"203.0.113.10"},{"name":"v4.ident.me","ip":"203.0.113.10"}],"claudeAsked":true,"claude":[{"name":"claude.ai","ip":"203.0.113.10","loc":"NL"},{"name":"api.anthropic.com","ip":"203.0.113.10","loc":"NL"}],"country":"NL","countryIP":"203.0.113.10","netChanged":false,"fwPrograms":3,"fwSites":true,"dns":1,"ipv6":false,"claudeRunning":true,"allowedNow":true,"why":""}'
            wrong = '{"time":"2026-01-01T12:00:00","admin":true,"vpn":true,"proxyOn":true,"proxy":"127.0.0.1:10809","tunnel":false,"route":"Wi-Fi","allowed":["203.0.113.10"],"services":[{"name":"api.ipify.org","ip":"198.51.100.7"},{"name":"checkip.amazonaws.com","ip":"198.51.100.7"},{"name":"ipv4.icanhazip.com","ip":null},{"name":"v4.ident.me","ip":"198.51.100.7"}],"claudeAsked":false,"claude":[],"country":"DE","countryIP":"198.51.100.7","netChanged":false,"fwPrograms":3,"fwSites":true,"dns":1,"ipv6":true,"claudeRunning":false,"allowedNow":false,"why":"wrong"}'
        }
        foreach ($sk in 'good', 'wrong') {
            $fw = New-FullCheckWindow; $fw.StartPosition = 'Manual'; $fw.Location = New-Object System.Drawing.Point(-5000, -5000); $fw.ShowInTaskbar = $false
            $fw.Show(); [System.Windows.Forms.Application]::DoEvents(); $script:FC.Timer.Stop(); $script:FC.Requested = [DateTime]::MinValue
            Show-FullCheckResult ($samples[$sk] | ConvertFrom-Json); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.Application]::DoEvents()
            $bmp = New-Object System.Drawing.Bitmap $fw.Width, $fw.Height
            $fw.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $fw.Width, $fw.Height)); $bmp.Save((Join-Path $PreviewOut "fullcheck-$sk-$theme.png"))
            if ($sk -eq 'good' -and $theme -eq 'light') { [System.IO.File]::WriteAllText((Join-Path $PreviewOut 'fullcheck-copy.txt'), (Get-FullCheckText), (New-Object System.Text.UTF8Encoding($true))) }
            $fw.Close()
        }
        try { Remove-Item $FullFlag -ErrorAction SilentlyContinue } catch { }
    }
    if ($TestSave) {
        # self-test of the Save button on a copy of the allowed-IP file
        $script:AllowedFile = Join-Path $PreviewOut 'allowed-test.txt'; $script:CheckFlag = Join-Path $PreviewOut 'flag-test'; $script:EventsFile = Join-Path $PreviewOut 'events-test.log'
        $dlg = New-IPDialog @{ State = 'ok'; Why = 'ok'; ExitIP = '203.0.113.10'; Allowed = @('203.0.113.10') }
        $dlg.StartPosition = 'Manual'; $dlg.Location = New-Object System.Drawing.Point(-5000, -5000); $dlg.ShowInTaskbar = $false; $dlg.Show()
        $script:D.Box.Text = '1.2.3'; $dlg.AcceptButton.PerformClick(); "bad input -> error: $($script:D.Err.Text)"
        $script:D.Box.Text = '203.0.113.10, 192.0.2.44'; $dlg.AcceptButton.PerformClick()
        "saved file: $((Get-Content $script:AllowedFile) -join ' | ')   flag: $(Test-Path $script:CheckFlag)"
    }
    "menu size: $($menu.Width) x $($menu.Height)"
    $tray.Dispose(); exit 0
}

$tray.Visible = $true
[void](Update-Tray)
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$timer.add_Tick({
    [void](Update-Tray)
    $rf = Join-Path $Dir 'open-report.flag'
    if ([System.IO.File]::Exists($rf)) { try { [System.IO.File]::Delete($rf) } catch { }; Show-LogWindow }
})
# The shield lives in the ^ menu next to the clock, like other apps (Windows decides; nothing is forced).
# Version 1.1.1 pinned it next to the clock; undo that once.
$unpinMark = Join-Path $Dir 'tray-unpinned.flag'
if (-not (Test-Path $unpinMark)) {
    try {
        Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction Stop | ForEach-Object {
            $p = Get-ItemProperty $_.PSPath
            if ($p.ExecutablePath -match 'powershell\.exe$' -and $p.IsPromoted -eq 1) { Set-ItemProperty $_.PSPath -Name IsPromoted -Value 0 -Type DWord }
        }
        [System.IO.File]::WriteAllText($unpinMark, '')
    } catch { }
}
$timer.Start()
[System.Windows.Forms.Application]::Run()
$timer.Stop(); $tray.Visible = $false; $tray.Dispose()
