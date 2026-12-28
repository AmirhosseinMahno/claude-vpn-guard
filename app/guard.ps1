# Claude VPN Guard (v2 - works with any VPN: Happ, v2rayN, WireGuard, OpenVPN, ...)
#
# Claude is allowed ONLY when the public (exit) IP is exactly one of the allowed IPs.
#  1) Firewall: Claude programs + Claude/Anthropic servers are blocked on every real network
#     adapter (Wi-Fi, Ethernet, ...). Only VPN tunnel adapters and local proxies can reach them.
#  2) Lockdown: while the exit IP is not verified, Claude is blocked on ALL adapters.
#  3) DNS: Claude domain names are only resolved through the VPN (never via your ISP's DNS).
#  4) Watchdog (Windows reports network changes at once; main loop every 100 ms): any network change (proxy on/off, route changes) blocks Claude
#     at once until the exit IP is verified again. Claude processes are killed while blocked.
#  5) Exit IP check: through the VPN only, 4 services asked at the same time.
#     Every 1 s while Claude runs or is blocked, every 10 s otherwise, and immediately after any network
#     change, after sleep, or when Claude starts. It has its own thread, so nothing else can delay it; if it
#     ever stops giving answers, Claude is blocked (see "stale" in the main loop).
#  6) "Allowed" is never assumed: a guard that has just started is blocked until it has verified the IP itself.
#
# Usage:
#   guard.ps1                    -> run the guard (started at logon, elevated)
#   guard.ps1 -Check             -> show status once and exit (exit code 0 = allowed)
#   guard.ps1 -SetIP 1.2.3.4     -> set the allowed exit IP(s) (comma separated)
#   guard.ps1 -AllowCurrentIP    -> add the current exit IP to the allowed list
#   guard.ps1 -FirewallOnce      -> apply firewall + DNS rules once and exit (admin)
#   guard.ps1 -DryRun            -> show what the firewall rules would be, change nothing
param(
    [switch]$Check,
    [switch]$FirewallOnce,
    [switch]$AllowCurrentIP,
    [string]$SetIP,
    [switch]$DryRun,
    [switch]$Handover,      # used by setup.ps1: verify the IP now, so the guard that starts next need not close Claude
    [int]$IntervalMs = 100
)

# ---------- shared code (used by both threads) ----------
$Shared = @'
$RulePrefix      = 'ClaudeVpnGuard-Block'
$LockdownPrefix  = 'ClaudeVpnGuard-Lockdown'
$DataDir         = Split-Path $LogFile
$EventsFile      = Join-Path $DataDir 'events.log'
# Settings that decide what is allowed live in "config": only admins can change it (Users can only read),
# so no normal program can quietly add its own IP or call Wi-Fi a "VPN".
$ConfigDir       = Join-Path $DataDir 'config'
$AllowedExitFile = Join-Path $ConfigDir 'allowed-exit-ips.txt'
$LearnedFile     = Join-Path $ConfigDir 'learned-ips.txt'
$ExtraTunnelFile = Join-Path $ConfigDir 'tunnel-adapters.txt'
$HeartbeatFile   = Join-Path $ConfigDir 'heartbeat'            # the guard writes it every 2 s; watchdog.ps1 reads it
$ProgramsFile    = Join-Path $ConfigDir 'programs.txt'         # Claude program files (for the watchdog's lockdown)
$GuardUserFile   = Join-Path $ConfigDir 'guard-user.txt'       # SID of the user the guard protects (the watchdog locks that user's browsers)
$WatchdogFlag    = Join-Path $ConfigDir 'watchdog-lock.flag'   # the watchdog locked Claude while the guard was away
$HandoverFile    = Join-Path $ConfigDir 'handover.txt'         # a reloading guard tells the next one what it has just verified
[System.Net.ServicePointManager]::DefaultConnectionLimit = 16

# Anthropic's own network + CDN addresses for site assets
# (35.190.46.17 = downloads.claude.ai, 34.50.145.103 = pivot.claude.ai)
$ClaudeIPs = @('160.79.104.0/21', '2607:6bc0::/48', '34.36.57.103', '34.120.108.227', '35.190.46.17', '2600:1901:0:b25e::', '34.50.145.103')
# DNS servers used ONLY for Claude names (through the VPN); blocked outside the VPN
$ClaudeDnsServers = @('9.9.9.9', '149.112.112.112')
$ClaudeDomains = 'claude.ai', 'claude.com', 'anthropic.com', 'claudeusercontent.com', 'claudemcpcontent.com'
$ClaudeNames = 'claude.ai','www.claude.ai','api.claude.ai','assets.claude.ai','claude.com','www.claude.com',
               'anthropic.com','www.anthropic.com','api.anthropic.com','a-api.anthropic.com','a-cdn.anthropic.com',
               'console.anthropic.com','docs.anthropic.com','statsig.anthropic.com','mcp-proxy.anthropic.com',
               'claudeusercontent.com','claudemcpcontent.com','downloads.claude.ai','pivot.claude.ai','preview.claude.ai',
               'preview.claude.com','code.claude.com','platform.claude.com','support.claude.com','bridge.claudeusercontent.com',
               'assets-proxy.anthropic.com'
# Claude names on addresses shared with other companies' sites (microsoft365.mcp.claude.com is on Google's own
# servers). Blocking such an address would break other sites, so while Claude is blocked the NAME is blocked.
$SharedHostSuffix = '.mcp.claude.com'
# IPv4-only "what is my IP" services
$ExitEndpoints = 'https://api.ipify.org', 'https://checkip.amazonaws.com', 'https://ipv4.icanhazip.com', 'https://v4.ident.me'
$ExitPairs     = @(@('https://api.ipify.org', 'https://checkip.amazonaws.com'), @('https://ipv4.icanhazip.com', 'https://v4.ident.me'))
# Claude's own servers report the IP THEY see (exactly Claude's path). Used only while Claude is
# already running (Claude talks to them anyway), so the check itself never reveals a new IP to Claude.
$ClaudeTraceEndpoints = 'https://claude.ai/cdn-cgi/trace', 'https://api.anthropic.com/cdn-cgi/trace'
# Adapters that count as a VPN tunnel (besides virtual adapters). IPv6 transition tunnels are NOT VPNs.
$TunnelPattern    = 'wintun|wireguard|tap-windows|\btap\b|\btun\b|vpn|happ|xray|v2ray|sing-?box|clash|hiddify|outline|nekoray|amnezia|warp|openvpn|tunnel'
$NotTunnelPattern = 'teredo|6to4|isatap|ip-https|loopback'
$ProbeIP = '160.79.104.10'   # a Claude server, used to see which adapter Claude traffic would use

if (-not ('CvgNative' -as [type])) {
    # CvgWatch: Windows itself tells us (in compiled code, no PowerShell work) when a route, an adapter or an
    # address changes. The 100 ms watch then only compares a counter and the proxy setting, and does the
    # full (slower) network check only when something really changed, or once a second as a safety net.
    Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Threading;
public static class CvgNative { [DllImport("iphlpapi.dll")] public static extern int GetBestInterface(uint dwDestAddr, out uint pdwBestIfIndex); }
public static class CvgWatch {
    [UnmanagedFunctionPointer(CallingConvention.Winapi)] public delegate void ChangeCallback(IntPtr context, IntPtr row, int type);
    [DllImport("iphlpapi.dll")] static extern int NotifyRouteChange2(ushort family, ChangeCallback cb, IntPtr context, [MarshalAs(UnmanagedType.U1)] bool initial, out IntPtr handle);
    [DllImport("iphlpapi.dll")] static extern int NotifyIpInterfaceChange(ushort family, ChangeCallback cb, IntPtr context, [MarshalAs(UnmanagedType.U1)] bool initial, out IntPtr handle);
    [DllImport("iphlpapi.dll")] static extern int NotifyUnicastIpAddressChange(ushort family, ChangeCallback cb, IntPtr context, [MarshalAs(UnmanagedType.U1)] bool initial, out IntPtr handle);
    static long gen;
    static readonly ChangeCallback keep = OnChange;   // kept in a field so it is never garbage collected
    static IntPtr h1, h2, h3;
    static bool started;
    static readonly object gate = new object();
    static void OnChange(IntPtr c, IntPtr r, int t) { Interlocked.Increment(ref gen); }
    public static long Gen { get { return Interlocked.Read(ref gen); } }
    // Time that does NOT run while the PC sleeps (ms), and how long the PC has slept since Windows started (ms).
    [DllImport("kernel32.dll")] static extern bool QueryUnbiasedInterruptTime(out ulong t);
    [DllImport("kernel32.dll")] static extern ulong GetTickCount64();
    public static long AwakeMs() { ulong u; QueryUnbiasedInterruptTime(out u); return (long)(u / 10000); }
    public static long SleptMs() { return (long)GetTickCount64() - AwakeMs(); }
    // Ends processes in the background, all at the same time, so the firewall lock does not have to wait for it.
    public static void KillAsync(int[] ids) {
        foreach (int id in ids) {
            int x = id;
            var t = new Thread(() => { try { using (var p = System.Diagnostics.Process.GetProcessById(x)) p.Kill(); } catch { } });
            t.IsBackground = true; t.Start();
        }
    }
    public static bool Start() {
        lock (gate) {
            if (started) return true;
            int a = NotifyRouteChange2(0, keep, IntPtr.Zero, false, out h1);
            int b = NotifyIpInterfaceChange(0, keep, IntPtr.Zero, false, out h2);
            int c = NotifyUnicastIpAddressChange(0, keep, IntPtr.Zero, false, out h3);
            started = (a == 0 && b == 0 && c == 0);
            return started;
        }
    }
    [DllImport("iphlpapi.dll")] static extern int GetExtendedTcpTable(IntPtr table, ref int size, bool order, int af, int tableClass, int reserved);
    [DllImport("iphlpapi.dll")] static extern int SetTcpEntry(int[] row);
    // Ends (resets) every IPv4 TCP connection from one of the given programs (browsers) to a local port of the VPN
    // app: every port its core (xray, sing-box ...) listens on, plus every proxy port seen in the Windows settings
    // since the guard started. This works even after the VPN app has already switched the proxy setting off.
    // The browsers open new connections at once, and those follow the new proxy settings. Needs admin.
    static readonly string[] coreNames = { "xray", "v2ray", "sing-box", "singbox", "clash", "mihomo", "happ", "hiddify", "nekoray", "nekobox", "v2rayn", "outline", "amnezia", "tun2socks", "wireproxy" };
    static readonly System.Collections.Generic.HashSet<int> seenPorts = new System.Collections.Generic.HashSet<int>();
    public static void RememberPort(int p) { if (p > 0) lock (seenPorts) seenPorts.Add(p); }
    public static int ResetProxyConnections(int[] pids) {
        int size = 0; GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);   // AF_INET, TCP_TABLE_OWNER_PID_ALL
        size += 8192; IntPtr buf = Marshal.AllocHGlobal(size); int done = 0;
        try {
            if (GetExtendedTcpTable(buf, ref size, false, 2, 5, 0) != 0) return -1;
            int n = Marshal.ReadInt32(buf);
            var ports = new System.Collections.Generic.HashSet<int>();
            lock (seenPorts) foreach (var p in seenPorts) ports.Add(p);
            var nameOf = new System.Collections.Generic.Dictionary<int, string>();
            for (int i = 0; i < n; i++) {   // pass 1: ports the VPN core listens on (2 = LISTEN)
                IntPtr r = new IntPtr(buf.ToInt64() + 4 + i * 24);
                if (Marshal.ReadInt32(r) != 2) continue;
                int pid = Marshal.ReadInt32(r, 20), lp = Marshal.ReadInt32(r, 8);
                string nm;
                if (!nameOf.TryGetValue(pid, out nm)) { try { nm = System.Diagnostics.Process.GetProcessById(pid).ProcessName.ToLowerInvariant(); } catch { nm = ""; } nameOf[pid] = nm; }
                foreach (var c in coreNames) if (nm.Contains(c)) { ports.Add(((lp & 0xFF) << 8) | ((lp >> 8) & 0xFF)); break; }
            }
            for (int i = 0; i < n; i++) {   // pass 2: end browser connections to those ports (5 = ESTABLISHED)
                IntPtr r = new IntPtr(buf.ToInt64() + 4 + i * 24);
                int state = Marshal.ReadInt32(r), lAddr = Marshal.ReadInt32(r, 4), lPort = Marshal.ReadInt32(r, 8);
                int rAddr = Marshal.ReadInt32(r, 12), rPort = Marshal.ReadInt32(r, 16), pid = Marshal.ReadInt32(r, 20);
                int rp = ((rPort & 0xFF) << 8) | ((rPort >> 8) & 0xFF);
                if (state != 5 || (rAddr & 0xFF) != 127 || !ports.Contains(rp) || Array.IndexOf(pids, pid) < 0) continue;   // 127.x.x.x
                if (SetTcpEntry(new int[] { 12, lAddr, lPort, rAddr, rPort }) == 0) done++;   // 12 = DELETE_TCB
            }
        } finally { Marshal.FreeHGlobal(buf); }
        return done;
    }    // ---- browser lock, in compiled code so it reacts within milliseconds ----
    // While "blocked": Claude's sites are on the system proxy bypass list (so browsers send them DIRECTLY, where
    // the firewall stops them), and the browsers' open connections to the VPN app's proxy are ended. A watcher
    // thread puts the bypass back the moment anything (the VPN app reconnecting) rewrites the proxy settings.
    const string IS = @"Software\Microsoft\Windows\CurrentVersion\Internet Settings";
    static volatile bool blocked;
    static string[] hosts = new string[0], browsers = new string[0];
    static Thread watcher;
    static readonly object lk = new object();
    public static int Resets, Reasserts;
    [DllImport("advapi32.dll")] static extern int RegNotifyChangeKeyValue(Microsoft.Win32.SafeHandles.SafeRegistryHandle key, bool subtree, int filter, IntPtr ev, bool async);
    static int ProxyPort() {
        using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(IS)) {
            string s = k == null ? "" : (k.GetValue("ProxyServer") as string ?? "");
            foreach (var part in s.Split(';')) {
                var p = part.Contains("=") ? part.Substring(part.IndexOf('=') + 1) : part;
                p = p.Trim();
                if (p.StartsWith("127.0.0.1:") || p.StartsWith("localhost:")) { int v; if (int.TryParse(p.Substring(p.LastIndexOf(':') + 1), out v)) return v; }
            }
        }
        return 0;
    }
    static int[] BrowserPids() {
        var l = new System.Collections.Generic.List<int>();
        foreach (var n in browsers) foreach (var p in System.Diagnostics.Process.GetProcessesByName(n)) l.Add(p.Id);
        return l.ToArray();
    }
    // makes the bypass list right for the current state; true = it had to change it
    static bool EnsureBypass() {
        using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(IS, true)) {
            if (k == null) return false;
            string cur = k.GetValue("ProxyOverride") as string ?? "";
            var rest = new System.Collections.Generic.List<string>();
            foreach (var x in cur.Split(';')) if (x.Length > 0 && Array.IndexOf(hosts, x) < 0) rest.Add(x);
            var all = new System.Collections.Generic.List<string>();
            if (blocked) all.AddRange(hosts);
            all.AddRange(rest);
            string want = string.Join(";", all.ToArray());
            if (want == cur) return false;
            k.SetValue("ProxyOverride", want);
        }
        ProxyChanged();
        return true;
    }
    static void ResetNow() { RememberPort(ProxyPort()); int n = ResetProxyConnections(BrowserPids()); if (n > 0) Resets += n; }
    static void Watch() {
        while (true) {
            try {
                using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(IS))
                using (var ev = new AutoResetEvent(false)) {
                    // REG_NOTIFY_CHANGE_LAST_SET (4): any value written in Internet Settings
                    if (RegNotifyChangeKeyValue(k.Handle, false, 4, ev.SafeWaitHandle.DangerousGetHandle(), true) != 0) { Thread.Sleep(100); continue; }
                    ev.WaitOne(1000);
                }
                if (blocked) lock (lk) { if (blocked && EnsureBypass()) { Reasserts++; ResetNow(); } }
            } catch { Thread.Sleep(100); }
        }
    }
    public static void SetBlocked(bool on, string[] bypassHosts, string[] browserNames) {
        lock (lk) {
            hosts = bypassHosts; browsers = browserNames;
            if (watcher == null) { watcher = new Thread(Watch); watcher.IsBackground = true; watcher.Start(); }
            blocked = on;
            EnsureBypass();
            if (on) {
                ResetNow();
                // again a few times in the next 1.5 s: a browser may reconnect before it has read the new proxy settings
                var t = new Thread(() => { foreach (int ms in new[] { 150, 350, 1000 }) { Thread.Sleep(ms); if (!blocked) return; lock (lk) { ResetNow(); } } });
                t.IsBackground = true; t.Start();
            }
        }
    }
    public static bool IsBlocked { get { return blocked; } }
    [DllImport("wininet.dll", SetLastError = true)] static extern bool InternetSetOption(IntPtr h, int option, IntPtr buffer, int length);
    public static void ProxyChanged() {
        InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);   // INTERNET_OPTION_SETTINGS_CHANGED
        InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);   // INTERNET_OPTION_REFRESH
    }
    static string lastSrv = null;
    public static string ProxySig() {
        using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Internet Settings")) {
            if (k == null) return "none";
            string srv = k.GetValue("ProxyServer") as string ?? "";
            if (srv != lastSrv) { lastSrv = srv; RememberPort(ProxyPort()); }
            return k.GetValue("ProxyEnable") + "|" + srv + "|" + k.GetValue("AutoConfigURL");
        }
    }
}
"@
}
Add-Type -AssemblyName System.Net.Http

# ---------- logs ----------
function Write-LogLine($file, $line) {
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $fi = New-Object System.IO.FileInfo $file
            if ($fi.Exists -and $fi.Length -gt 2MB) {
                $old = "$file.old"
                if (Test-Path $old) { Remove-Item $old -Force }
                Move-Item $file $old -Force
            }
            [System.IO.File]::AppendAllText($file, $line + "`r`n", [System.Text.Encoding]::UTF8)
            return
        } catch { Start-Sleep -Milliseconds 20 }
    }
}
# Technical log (English, milliseconds)
function Write-GuardLog($msg) { Write-LogLine $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')  $msg" }
# Simple log (Persian, only the important events)
function Write-Event($msg) { Write-LogLine $EventsFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" }

# "45 ثانیه", "6 دقیقه و 28 ثانیه", "18 ساعت و 3 دقیقه"
function Format-Span([double]$secs) {
    $s = [int][Math]::Max(0, [Math]::Round($secs))
    if ($s -lt 60) { return "$s ثانیه" }
    $m = [int][Math]::Floor($s / 60)
    if ($m -lt 60) { return "$m دقیقه و $($s % 60) ثانیه" }
    return "$([int][Math]::Floor($m / 60)) ساعت و $($m % 60) دقیقه"
}

# Handover: a guard that reloads itself (update) has just verified the exit IP. It leaves a note in the
# admin-only config folder, so the next guard need not close Claude. Valid for 15 s, once, and only if the
# network is still exactly the same and the IP is still allowed. Without a valid note a guard starts BLOCKED.
function Write-Handover($key, $ip) { try { [System.IO.File]::WriteAllText($HandoverFile, "$([CvgWatch]::AwakeMs())`t$([CvgWatch]::SleptMs())`t$key`t$ip") } catch { } }
function Read-Handover($key) {
    try {
        if (-not [System.IO.File]::Exists($HandoverFile)) { return $null }
        $p = [System.IO.File]::ReadAllText($HandoverFile) -split "`t"; [System.IO.File]::Delete($HandoverFile)
        $age = [CvgWatch]::AwakeMs() - [long]$p[0]
        if ($p.Count -eq 4 -and $age -ge 0 -and $age -le 15000 -and [Math]::Abs([CvgWatch]::SleptMs() - [long]$p[1]) -lt 2000 -and
            $p[2] -eq $key -and (Get-AllowedExitIPs) -contains $p[3]) { return $p[3] }
    } catch { }
    return $null
}

# ---------- allowed exit IPs ----------
function Get-AllowedExitIPs {
    # Read again before believing "empty": the list may be being saved at this very moment, and an empty list closes Claude.
    for ($try = 0; $try -lt 3; $try++) {
        if ($try) { Start-Sleep -Milliseconds 25 }
        $l = @()
        try { $l = @([System.IO.File]::ReadAllLines($AllowedExitFile) | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) } catch { }
        if ($l.Count -gt 0) { return $l }
    }
    return @()
}
# The list is swapped in one go (never empty or half written in between).
function Save-AllowedExitIPs([string[]]$list) {
    $tmp = "$AllowedExitFile.tmp"; [System.IO.File]::WriteAllLines($tmp, $list)
    if (-not [System.IO.File]::Exists($AllowedExitFile)) { [System.IO.File]::Move($tmp, $AllowedExitFile); return }
    for ($try = 0; $try -lt 20; $try++) {   # someone is reading it right now -> a moment later
        try { [System.IO.File]::Replace($tmp, $AllowedExitFile, [NullString]::Value); return } catch { Start-Sleep -Milliseconds 25 }
    }
    [System.IO.File]::WriteAllLines($AllowedExitFile, $list); [System.IO.File]::Delete($tmp)
}

# Makes "config" admin-only (Users: read only) and moves settings of older versions into it. Needs admin.
function Protect-ConfigDir {
    if (-not (Test-Path $ConfigDir)) { New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null }
    foreach ($n in 'allowed-exit-ips.txt', 'learned-ips.txt', 'tunnel-adapters.txt') {
        $old = Join-Path $DataDir $n; $new = Join-Path $ConfigDir $n
        if (Test-Path $old) {
            if (-not (Test-Path $new)) { [System.IO.File]::WriteAllText($new, [System.IO.File]::ReadAllText($old)) }
            Remove-Item $old -Force -ErrorAction SilentlyContinue
        }
    }
    $ic = Join-Path $env:SystemRoot 'System32\icacls.exe'
    & $ic $ConfigDir /setowner '*S-1-5-32-544' /T /C /Q | Out-Null
    & $ic $ConfigDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /C /Q | Out-Null
    Get-ChildItem $ConfigDir -Force -ErrorAction SilentlyContinue | ForEach-Object { & $ic $_.FullName /reset /T /C /Q | Out-Null }
    # Installed (data under ProgramData): Users may create and change files INSIDE the data folder (the tray's
    # flags and reports), but not delete or rename the folder itself, so "config" can never be swapped out.
    if ($env:ProgramData -and $DataDir -like "$env:ProgramData\*") {
        & $ic $DataDir /remove:g '*S-1-5-32-545' /C /Q | Out-Null
        & $ic $DataDir /grant '*S-1-5-32-545:(OI)(CI)(IO)M' /C /Q | Out-Null
    }
}

# ---------- network state (fast, no WMI) ----------
$script:ExtraTunnels = @()
if (Test-Path $ExtraTunnelFile) { $script:ExtraTunnels = @(Get-Content $ExtraTunnelFile | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

function Test-TunnelNic($name, $desc, $type) {
    $text = "$name $desc"
    if ($text -match $NotTunnelPattern) { return $false }
    if ($script:ExtraTunnels -contains $name) { return $true }
    if ("$type" -eq '53') { return $true }          # virtual adapter (TUN/TAP/WireGuard...)
    return ($text -match $TunnelPattern)
}

function Get-ProxyState {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Internet Settings')
    $en = $k.GetValue('ProxyEnable'); $srv = $k.GetValue('ProxyServer'); $pac = $k.GetValue('AutoConfigURL'); $k.Close()
    $target = $null
    if ($en -eq 1 -and $srv) {
        $s = ($srv -split ';')[0]
        if ($s -match '=') { $s = ($s -split '=', 2)[1] }
        $target = $s.Trim()
    } elseif ($pac -and $pac -match '^[a-zA-Z]+://([^/]+)') {
        $target = $Matches[1]
    }
    if (-not $target) { return @{ On = $false; Live = $false; Key = 'proxy:off'; Text = 'off' } }
    $cut = $target.LastIndexOf(':')
    if ($cut -gt 0) { $h = $target.Substring(0, $cut); $port = [int]$target.Substring($cut + 1) } else { $h = $target; $port = 80 }
    $live = $true
    if ($h -in '127.0.0.1', 'localhost', '::1', '[::1]') {
        $live = $false
        foreach ($l in [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()) {
            if ($l.Port -eq $port) { $live = $true; break }
        }
    }
    return @{ On = $true; Live = $live; Key = "proxy:${target}:$live"; Text = "$target ($(if ($live) { 'working' } else { 'NOT working' }))" }
}

function Get-RouteState {
    $dest = [BitConverter]::ToUInt32([System.Net.IPAddress]::Parse($ProbeIP).GetAddressBytes(), 0)
    $idx = [uint32]0
    if ([CvgNative]::GetBestInterface($dest, [ref]$idx) -ne 0) { return @{ Tunnel = $false; Key = 'route:none'; Name = 'none' } }
    foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        try {
            $p = $ni.GetIPProperties().GetIPv4Properties()
            if ($p -and $p.Index -eq $idx) {
                $t = Test-TunnelNic $ni.Name $ni.Description ([int]$ni.NetworkInterfaceType)
                return @{ Tunnel = $t; Key = "route:${idx}:$($ni.Name)"; Name = $ni.Name }
            }
        } catch { }
    }
    return @{ Tunnel = $false; Key = "route:$idx"; Name = "#$idx" }
}

# VPN "present" = traffic would go through a working local proxy or through a VPN tunnel adapter
function Get-VpnState {
    $px = Get-ProxyState
    $rt = Get-RouteState
    $present = if ($px.On) { $px.Live } else { $rt.Tunnel }
    return @{ Present = [bool]$present; Key = "$($px.Key)|$($rt.Key)"; Proxy = $px; Route = $rt }
}

# ---------- exit IP (asked through the VPN only; several services at the same time) ----------
function Get-ExitIP($Urls = $ExitEndpoints, [int]$TimeoutMs = 4000) {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $h = New-Object System.Net.Http.HttpClientHandler
    $h.UseProxy = $true
    $h.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
    $h.UseCookies = $false
    $c = New-Object System.Net.Http.HttpClient($h)
    $c.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
    $c.DefaultRequestHeaders.Add('Cache-Control', 'no-cache, no-store')
    try {
        $tasks = New-Object System.Collections.ArrayList
        foreach ($u in $Urls) { [void]$tasks.Add($c.GetStringAsync($u)) }
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        while ($tasks.Count -gt 0) {
            $left = [int]($deadline - (Get-Date)).TotalMilliseconds
            if ($left -le 0) { break }
            $arr = [System.Threading.Tasks.Task[]]$tasks.ToArray([System.Threading.Tasks.Task])
            $i = [System.Threading.Tasks.Task]::WaitAny($arr, $left)
            if ($i -lt 0) { break }
            $t = $tasks[$i]; $tasks.RemoveAt($i)
            if ($t.Status -eq 'RanToCompletion') {
                $ip = $null
                $body = $t.Result
                $txt = if ($body -match '(?m)^ip=(\S+)') { $Matches[1] } else { $body.Trim() }   # trace format "ip=x.x.x.x"
                if ([System.Net.IPAddress]::TryParse($txt, [ref]$ip) -and $ip.AddressFamily -eq 'InterNetwork') {
                    # Claude's servers also say which country they see; remember it for the tray icon
                    if ($global:CvgSync -and $body -match '(?m)^loc=([A-Z]{2})') { $global:CvgSync.TraceSeen = "$($ip.ToString())|$($Matches[1])" }
                    return $ip.ToString()
                }
            }
        }
    } catch { } finally { $c.Dispose() }
    return $null
}

# Ask several addresses at the same time and wait for all of them (up to the timeout).
# Returns url -> answer text (only the ones that answered). Through the VPN only, like Get-ExitIP.
function Get-Bodies($Urls, [int]$TimeoutMs = 5000, [string]$Accept = '') {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $h = New-Object System.Net.Http.HttpClientHandler
    $h.UseProxy = $true; $h.Proxy = [System.Net.WebRequest]::GetSystemWebProxy(); $h.UseCookies = $false
    $c = New-Object System.Net.Http.HttpClient($h)
    $c.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
    $c.DefaultRequestHeaders.Add('Cache-Control', 'no-cache, no-store')
    if ($Accept) { $c.DefaultRequestHeaders.Add('Accept', $Accept) }
    $out = @{}
    try {
        $tasks = @{}
        foreach ($u in $Urls) { $tasks[$u] = $c.GetStringAsync($u) }
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($tasks.Values), $TimeoutMs) } catch { }
        foreach ($u in $Urls) { if ($tasks[$u].Status -eq 'RanToCompletion') { $out[$u] = $tasks[$u].Result } }
    } catch { } finally { $c.Dispose() }
    return $out
}
function Read-PlainIP($body) {
    if (-not $body) { return $null }
    $ip = $null; $t = $body.Trim()
    if ([System.Net.IPAddress]::TryParse($t, [ref]$ip) -and $ip.AddressFamily -eq 'InterNetwork') { return $ip.ToString() }
    return $null
}
# Cloudflare "trace" answer: ip=..., loc=NL (country), colo=AMS (Cloudflare city)
function Read-Trace($body) {
    if (-not $body) { return $null }
    $o = @{}
    foreach ($l in ($body -split "`n")) { $kv = $l.Trim() -split '=', 2; if ($kv.Count -eq 2) { $o[$kv[0]] = $kv[1] } }
    $ip = Read-PlainIP $o['ip']
    if (-not $ip) { return $null }
    return @{ IP = $ip; Loc = $o['loc']; Colo = $o['colo'] }
}
# Country of the exit IP, as Cloudflare sees it (Claude sits behind the same kind of servers).
# Not a Claude server, so it is safe to ask even when the IP is wrong.
$CountryEndpoints = 'https://www.cloudflare.com/cdn-cgi/trace', 'https://1.1.1.1/cdn-cgi/trace'

# ---------- Claude programs ----------
$script:CompanyCache = @{}
function Test-AnthropicFile($path) {
    if (-not $path) { return $false }
    if ($script:CompanyCache.ContainsKey($path)) { return $script:CompanyCache[$path] }
    $r = $false
    try { $r = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path).CompanyName -match 'Anthropic' } catch { }
    if (-not $r) { $r = ($path -like '*\WindowsApps\Claude_*' -or $path -like '*\Claude-Data\*') }
    $script:CompanyCache[$path] = $r
    return $r
}

# Process names to watch (default 'claude'; the background scan adds any other Anthropic program)
# The answer per process id is remembered (reading a program's file name is the slow part).
$script:PidCache = @{}
function Get-ClaudeProcesses($names) {
    if (-not $names) { $names = @('claude') }
    $list = @(); $seen = @{}
    foreach ($n in $names) {
        foreach ($p in [System.Diagnostics.Process]::GetProcessesByName($n)) {
            $seen[$p.Id] = $true
            $is = $script:PidCache[$p.Id]
            if ($null -eq $is) {
                $path = $null; try { $path = $p.MainModule.FileName } catch { }
                # fail closed: a process called "claude" whose file can't be read is treated as Claude
                $is = (Test-AnthropicFile $path) -or (-not $path -and $n -eq 'claude')
                if ($path) { $script:PidCache[$p.Id] = $is }   # file not readable: ask again next time
            }
            if ($is) { $list += $p }
        }
    }
    foreach ($k in @($script:PidCache.Keys)) { if (-not $seen.ContainsKey($k)) { $script:PidCache.Remove($k) } }
    return $list
}

function Find-AnthropicProcesses {
    $names = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
    $paths = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
    [void]$names.Add('claude')
    foreach ($p in [System.Diagnostics.Process]::GetProcesses()) {
        $path = $null; try { $path = $p.MainModule.FileName } catch { continue }
        if ($path -and (Test-AnthropicFile $path)) { [void]$names.Add($p.ProcessName); [void]$paths.Add($path) }
    }
    return @{ Names = @($names); Paths = @($paths) }
}

function Get-ClaudeConnections($procs) {
    if (-not $procs) { return @() }
    $byId = @{}; foreach ($p in $procs) { $byId[$p.Id] = $p.ProcessName }
    @(Get-NetTCPConnection -OwningProcess @($byId.Keys) -ErrorAction SilentlyContinue |
        Where-Object { $_.State -ne 'Listen' -and $_.State -ne 'Bound' } |
        ForEach-Object { "{0} pid={1} {2}:{3} -> {4}:{5} [{6}]" -f $byId[[int]$_.OwningProcess], $_.OwningProcess, $_.LocalAddress, $_.LocalPort, $_.RemoteAddress, $_.RemotePort, $_.State })
}

# All Claude program files on this PC (for firewall rules)
function Get-ClaudePrograms($extraPaths) {
    $p = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
    Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | ForEach-Object {
        # known file names, so a new version has its rule before it is even started once
        foreach ($n in 'app\Claude.exe', 'app\resources\cowork-svc.exe') { [void]$p.Add((Join-Path $_.FullName $n)) }
    }
    Get-ChildItem -Path "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Roaming\Claude-NativeHost\*\chrome-native-host.exe" -ErrorAction SilentlyContinue | ForEach-Object { [void]$p.Add($_.FullName) }
    $roots = @("$env:LOCALAPPDATA\Claude-Data") + @(Get-ChildItem "$env:LOCALAPPDATA\Packages" -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'LocalCache\Local\Claude-Data' })
    foreach ($r in $roots) {
        Get-ChildItem -Path "$r\*\claude-code\*\*\claude.exe" -ErrorAction SilentlyContinue | ForEach-Object { [void]$p.Add($_.FullName) }
    }
    # Other ways Claude can be installed (normal installer, Claude Code standalone)
    foreach ($r in "$env:LOCALAPPDATA\AnthropicClaude", "$env:LOCALAPPDATA\Programs\Claude", "$env:ProgramFiles\Claude", "$env:USERPROFILE\.local\bin", "$env:USERPROFILE\.claude\local") {
        if (Test-Path $r) { Get-ChildItem $r -Recurse -Filter '*.exe' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'claude*.exe' } | ForEach-Object { [void]$p.Add($_.FullName) } }
    }
    foreach ($x in @($extraPaths)) { if ($x) { [void]$p.Add($x) } }
    # versions that are gone (Claude was updated) need no rule: with every update the list, and so the lock, got slower
    return @($p | Where-Object { [System.IO.File]::Exists($_) } | Sort-Object)
}

# ---------- firewall / DNS ----------
function Get-AllClaudeIPs {
    $l = @($ClaudeIPs) + @($ClaudeDnsServers)
    if (Test-Path $LearnedFile) {
        # only real addresses: one bad line must never make the firewall update fail
        $l += @(Get-Content $LearnedFile | ForEach-Object { $_.Trim() } | Where-Object { $t = $null; $_ -and [System.Net.IPAddress]::TryParse(($_ -split '/')[0], [ref]$t) })
    }
    return @($l | Sort-Object -Unique)
}

# Every adapter that is NOT a VPN tunnel (Wi-Fi, Ethernet, mobile, hotspot, Hyper-V ...)
function Get-NonVpnInterfaces {
    $types = @{}
    foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) { $types[$ni.Name] = @([int]$ni.NetworkInterfaceType, $ni.Description) }
    $desc = @{}
    Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | ForEach-Object { $desc[$_.Name] = $_.InterfaceDescription }
    @(Get-NetIPInterface -ErrorAction SilentlyContinue | Select-Object -ExpandProperty InterfaceAlias -Unique | Where-Object {
        $a = $_
        if ($a -like 'Loopback*') { return $false }
        $t = if ($types.ContainsKey($a)) { $types[$a][0] } else { 0 }
        $d = if ($desc.ContainsKey($a)) { $desc[$a] } elseif ($types.ContainsKey($a)) { $types[$a][1] } else { '' }
        -not (Test-TunnelNic $a $d $t)
    } | Sort-Object)
}

function Test-IpInList($ip, $list) {
    $a = [System.Net.IPAddress]::Parse($ip).GetAddressBytes()
    foreach ($entry in $list) {
        $parts = $entry -split '/'
        $b = [System.Net.IPAddress]::Parse($parts[0]).GetAddressBytes()
        if ($a.Length -ne $b.Length) { continue }
        $bits = if ($parts.Count -gt 1) { [int]$parts[1] } else { $a.Length * 8 }
        $match = $true
        for ($i = 0; $i -lt $bits; $i++) {
            $mask = 0x80 -shr ($i % 8)
            if (($a[[math]::Floor($i / 8)] -band $mask) -ne ($b[[math]::Floor($i / 8)] -band $mask)) { $match = $false; break }
        }
        if ($match) { return $true }
    }
    return $false
}

$script:FwSignature = ''
function Update-Firewall($extraPaths, [switch]$WhatIf, [switch]$SkipDns) {
    $progs = Get-ClaudePrograms $extraPaths
    $ifs   = Get-NonVpnInterfaces
    $ips   = Get-AllClaudeIPs
    if ($WhatIf) { return @{ Programs = $progs; Interfaces = $ifs; IPs = $ips } }
    $sig = ($progs -join '|') + '#' + ($ifs -join '|') + '#' + ($ips -join '|')
    if ($sig -ne $script:FwSignature) {
        $script:FwSignature = ''   # stays empty if anything below fails, so the next round tries again
        # The new rules are added FIRST and the old ones removed after that: the wall is never open in between.
        $old = @(Get-NetFirewallRule -DisplayName "$RulePrefix*" -ErrorAction SilentlyContinue)
        if ($ifs.Count -eq 0) { return }   # no adapter could be read right now: keep the rules that are there, try again soon
        $made = @()
        try {
            $made += New-NetFirewallRule -DisplayName "$RulePrefix-AnthropicIPs" -Description 'Claude websites only through the VPN (all programs)' `
                -Direction Outbound -Action Block -RemoteAddress $ips -InterfaceAlias $ifs -Profile Any -ErrorAction Stop
            $i = 0
            foreach ($prog in $progs) {
                $i++
                $made += New-NetFirewallRule -DisplayName "$RulePrefix-$i" -Description 'Claude only through a VPN tunnel or local VPN proxy' `
                    -Direction Outbound -Action Block -Program $prog -InterfaceAlias $ifs -Profile Any -ErrorAction Stop
            }
        } catch {
            if ($made.Count -gt 0) { $made | Remove-NetFirewallRule -ErrorAction SilentlyContinue }   # the old rules are all still there
            throw
        }
        if ($old.Count -gt 0) { $old | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
        $script:FwSignature = $sig
        Write-GuardLog "firewall updated: $($progs.Count) program(s); blocked on: $($ifs -join ', ')"
        # the watchdog (SYSTEM) uses this list to lock Claude if the guard ever stops answering
        try { [System.IO.File]::WriteAllLines($ProgramsFile, [string[]]@($progs)) } catch { }
    }
    if ($SkipDns) { return }
    # DNS: Claude names are resolved only by $ClaudeDnsServers (which are blocked outside the VPN)
    $want = ($ClaudeDnsServers -join ',')
    $nrpt = @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'ClaudeVpnGuard' })
    if ($nrpt.Count -ne 1 -or (($nrpt[0].NameServers -join ',') -ne $want)) {
        $nrpt | ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force }
        $ns = foreach ($d in $ClaudeDomains) { $d; ".$d" }
        Add-DnsClientNrptRule -Namespace $ns -NameServers $ClaudeDnsServers -Comment 'ClaudeVpnGuard' | Out-Null
        Clear-DnsClientCache
        Write-GuardLog "DNS rule set: Claude names -> $want (only reachable through the VPN)"
    }
}

# While the exit IP is not verified: block Claude programs + Claude servers on ALL adapters.
# Through the firewall's COM interface (milliseconds per rule instead of a tenth of a second). It never touches the
# fast lock rule: only the main thread switches that one, on AND off, so a late "off" from here can not undo a new lock.
function Set-Lockdown([bool]$on, $extraPaths) {
    $fw = New-Object -ComObject HNetCfg.FwPolicy2
    $old = @(foreach ($r in $fw.Rules) { if ($r.Name -like "$LockdownPrefix*") { $r.Name } })
    if ($on) {
        $stamp = [DateTime]::Now.ToString('HHmmssfff'); $i = 0
        # Claude's own ranges + the addresses learned since (not the DNS servers: those stay usable through the VPN)
        $lockIPs = @(Get-AllClaudeIPs | Where-Object { $ClaudeDnsServers -notcontains $_ }) -join ','
        foreach ($prog in @('') + @(Get-ClaudePrograms $extraPaths)) {
            $r = New-Object -ComObject HNetCfg.FWRule
            if ($prog) { $i++; $r.Name = "$LockdownPrefix-$stamp-$i"; $r.Description = 'Claude blocked: exit IP not verified'; $r.ApplicationName = $prog }
            else { $r.Name = "$LockdownPrefix-$stamp-IPs"; $r.Description = 'Claude websites blocked: exit IP not verified' }
            $r.Direction = 2; $r.Action = 0; $r.Protocol = 256; $r.Profiles = 0x7FFFFFFF
            if (-not $prog) { $r.RemoteAddresses = $lockIPs }
            $r.Enabled = $true
            if (-not $prog) { $fw.Rules.Add($r) }
            else { try { $fw.Rules.Add($r) } catch { Write-GuardLog "lockdown rule for $prog failed: $($_.Exception.Message)" } }
        }
    }
    foreach ($n in $old) { $fw.Rules.Remove($n) }   # new ones first, then the old ones: no gap
    # names on addresses shared with other sites: while locked they are asked at an unused local address, which never answers
    $ln = @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'ClaudeVpnGuard-Lock' })
    if ($on -and $ln.Count -eq 0) { Add-DnsClientNrptRule -Namespace $SharedHostSuffix -NameServers '127.0.0.254' -Comment 'ClaudeVpnGuard-Lock' -ErrorAction SilentlyContinue | Out-Null; Clear-DnsClientCache }
    if (-not $on -and $ln.Count -gt 0) { $ln | ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force }; Clear-DnsClientCache }
}
# ---------- browsers ----------
# A browser does not talk to Claude itself: it talks to the VPN app's local proxy (127.0.0.1), and the VPN app
# talks to Claude. The firewall therefore cannot tell a claude.ai tab from any other page. So while Claude is
# blocked, the guard also:
#  1) puts Claude's sites on the system proxy's bypass list: requests from a tab that is already open then
#     go DIRECTLY, without the VPN app, and hit the firewall wall (or the lockdown rule on the VPN adapter), and
#  2) ends the browsers' open connections to the VPN app's local ports (CvgWatch, see Lock-Fast).
# Both are undone as soon as the allowed exit IP is verified.
# Versions 1.3.0 and older also set the Chrome / Edge / Brave policy "URLBlocklist". Not any more: Chrome reads
# registry policy only every 15 minutes (or after a Group Policy refresh), so it blocked too late and, worse,
# kept claude.ai blocked for up to 15 minutes after the right IP was back. Clear-BrowserPolicy removes what
# those versions (or the old watchdog) left behind, and never touches the user's own entries.
$BrowserPolicyKeys = 'HKLM:\SOFTWARE\Policies\Google\Chrome\URLBlocklist', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\URLBlocklist',
                     'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\URLBlocklist'
$BypassHosts = @(foreach ($d in $ClaudeDomains) { $d; "*.$d" })
function Clear-BrowserPolicy {
    $changed = $false
    foreach ($k in $BrowserPolicyKeys) {
        if (-not (Test-Path $k)) { continue }
        $it = Get-Item $k
        $cur = @($it.GetValueNames() | Where-Object { $_ -match '^\d+$' } | Sort-Object { [int]$_ } | ForEach-Object { [string]$it.GetValue($_) })
        $want = @($cur | Where-Object { $ClaudeDomains -notcontains $_ })   # never touch the user's own entries
        if (($want -join '|') -eq ($cur -join '|')) { continue }
        $changed = $true
        if ($want.Count -eq 0) { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue; continue }
        if (-not (Test-Path $k)) { New-Item $k -Force | Out-Null }
        foreach ($n in (Get-Item $k).GetValueNames()) { if ($n -match '^\d+$') { Remove-ItemProperty $k -Name $n } }
        $i = 0; foreach ($v in $want) { $i++; New-ItemProperty $k -Name "$i" -Value $v -PropertyType String -Force | Out-Null }   # Chrome needs 1, 2, 3 ... with no gap
    }
    return $changed
}
$BrowserNames = [string[]]@('chrome', 'msedge', 'brave', 'firefox', 'opera', 'vivaldi', 'claude')
$FastLockName = 'ClaudeVpnGuard-FastLock'   # not "...Lockdown*": it is created once and only switched on and off
# The instant part of the lock, done by the main thread the moment Claude becomes blocked (milliseconds):
#  firewall: Claude's server addresses blocked on ALL adapters (also the VPN tunnel), through the firewall's own
#  COM interface (much faster than the PowerShell cmdlets); then the browser lock in CvgWatch (bypass + reset).
# Created once; locking then only switches it on, which takes milliseconds. Only the main thread uses these functions.
function Initialize-FastLock {
    try {
        $fw = New-Object -ComObject HNetCfg.FwPolicy2
        $ips = @(Get-AllClaudeIPs | Where-Object { $ClaudeDnsServers -notcontains $_ }) -join ','
        $r = $null; try { $r = $fw.Rules.Item($FastLockName) } catch { }
        if ($r) { $r.RemoteAddresses = $ips }          # left by an earlier guard: keep it as it is (on or off), only refresh it
        else {
            $r = New-Object -ComObject HNetCfg.FWRule
            $r.Name = $FastLockName; $r.Description = 'Claude websites blocked at once while the exit IP is not verified (switched on/off by the guard)'
            $r.Direction = 2; $r.Action = 0; $r.Protocol = 256; $r.Profiles = 0x7FFFFFFF
            $r.RemoteAddresses = $ips; $r.Enabled = $false
            $fw.Rules.Add($r)
        }
        $script:FastFw = $fw
    } catch { Write-GuardLog "fast firewall rule error: $($_.Exception.Message)" }
}
function Lock-Fast {
    # firewall first (Claude's servers blocked on ALL adapters, also the VPN tunnel), then the browsers
    $ok = $false
    for ($try = 0; $try -lt 2 -and -not $ok; $try++) {
        try {
            if (-not $script:FastFw -or $try -gt 0) { Initialize-FastLock }
            $rule = $script:FastFw.Rules.Item($FastLockName); $rule.Enabled = $true
            $ok = [bool]$script:FastFw.Rules.Item($FastLockName).Enabled
        } catch { }
    }
    if (-not $ok) { Write-GuardLog 'fast firewall lock error: could not switch the rule on (the slower lockdown rules follow within ~1 s)' }
    try { [CvgWatch]::SetBlocked($true, $BypassHosts, $BrowserNames) } catch { Write-GuardLog "browser lock error: $($_.Exception.Message)" }
}
function Unlock-Fast {
    try { if (-not $script:FastFw) { Initialize-FastLock }; $script:FastFw.Rules.Item($FastLockName).Enabled = $false } catch { Write-GuardLog "fast firewall unlock error: $($_.Exception.Message)" }
    try { [CvgWatch]::SetBlocked($false, $BypassHosts, $BrowserNames) } catch { Write-GuardLog "browser unlock error: $($_.Exception.Message)" }
}
# Hourly: look up Claude's addresses (through the VPN only) and remember new ones.
# All names at once, at most ~10 s per service; what the first service did not answer is asked at the second.
function Update-ClaudeIPs {
    $known = Get-AllClaudeIPs
    $found = New-Object System.Collections.Generic.HashSet[string]
    $todo = @(foreach ($n in $ClaudeNames) { foreach ($t in 'A', 'AAAA') { "name=$n&type=$t" } }); $all = $todo.Count
    foreach ($svc in 'https://dns.google/resolve?', 'https://cloudflare-dns.com/dns-query?') {
        if ($todo.Count -eq 0) { break }
        $b = Get-Bodies @($todo | ForEach-Object { "$svc$_" }) 10000 'application/dns-json'
        $todo = @(foreach ($q in $todo) {
            $r = $null; try { if ($b["$svc$q"]) { $r = $b["$svc$q"] | ConvertFrom-Json } } catch { }
            if (-not $r) { $q; continue }
            foreach ($ans in @($r.Answer)) { if ($ans.type -eq 1 -or $ans.type -eq 28) { [void]$found.Add($ans.data) } }
        })
    }
    $ok = $all - $todo.Count
    $new = @($found | Where-Object {
        $ip = [System.Net.IPAddress]::Parse($_)
        -not ([System.Net.IPAddress]::IsLoopback($ip)) -and $_ -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|0\.|fe80:|fc|fd)' -and -not (Test-IpInList $_ $known)
    })
    if ($new.Count -gt 0) {
        Add-Content -Path $LearnedFile -Value $new
        Write-GuardLog "NEW Claude address(es) found and blocked outside VPN: $($new -join ', ')"
        Write-Event "آدرس جدید Claude پیدا و بیرون از VPN مسدود شد: $($new -join '، ')"
        return $true
    }
    Write-GuardLog "Claude address check: $ok of $all lookups OK, no new addresses"
    return $false
}

'@

# ---------- checker thread: ONLY the exit IP checks. Nothing slow may be added here. ----------
$Checker = @'
param($sync, $LogFile, $IsAdmin, $SharedCode)
. ([scriptblock]::Create($SharedCode))
$global:CvgSync = $sync
$lastExit = [DateTime]::MinValue; $lastTrace = [DateTime]::MinValue
$round = 0
$graceUntil = $null; $graceStart = $null; $graceGen = -1
$everOk = $false                       # has this guard verified the exit IP itself at least once?
function Set-ExitState($ok, $why, $ip, $allowed, $forGen = -1) {
    $prevOk = $sync.ExitOk; $prevWhy = $sync.Why
    # "OK" counts only for the network it was measured on (OkGen): if the network changes at this very moment,
    # the main thread has already raised NetGen and ignores this answer.
    if ($ok) { $sync.OkGen = $forGen; $sync.LastOkIP = $ip }
    $sync.ExitIP = $ip; $sync.Why = $why; $sync.ExitOk = $ok
    if ($ok) {
        if (-not $prevOk -or $prevWhy -ne '') {
            Write-GuardLog "exit IP verified: $ip -> Claude allowed"
        }
        return
    }
    if ($why -eq $prevWhy -and -not $prevOk) { return }   # nothing new
    # If Claude was allowed until now, the main thread writes the "blocked" event itself (with timing).
    # If it was already blocked (e.g. after a network change), say here why it stays blocked.
    # One block = one line when it starts (main thread) + one summary line when it ends (main thread).
    # In between, only a wrong server IP not seen yet in this block gets its own line (worth knowing at once);
    # everything else is collected for the summary. Without a block record (should not happen): old behaviour.
    $ev = -not $prevOk; $ep = $sync.Ep
    $note = switch ($why) { 'wrong' { "سرور اشتباه $ip" } 'split' { "Claude یه IP دیگه می‌دید $ip" } 'noanswer' { 'VPN جواب نمی‌داد' } 'novpn' { 'VPN وصل نبود' } 'noallowed' { 'IP مجاز تنظیم نشده بود' } }
    if ($ep -and $note -and -not $ep.Seen.Contains($note)) { [void]$ep.Seen.Add($note) }
    $newIP = $false
    if ($ip -and ($why -eq 'wrong' -or $why -eq 'split')) { if (-not $ep) { $newIP = $true } elseif (-not $ep.IPs.Contains($ip)) { [void]$ep.IPs.Add($ip); $newIP = $true } }
    switch ($why) {
        'wrong'     { Write-GuardLog "WRONG exit IP: $ip (allowed: $($allowed -join ', ')) -> Claude blocked"
                      if ($ev -and $newIP) { Write-Event $(if ($ip -eq $sync.LastOkIP) { "Claude مسدود موند — این IP از لیست مجاز حذف شده ($ip)" } else { "Claude مسدود موند — IP خود VPN عوض شده: $ip (مجاز: $($allowed -join '، '))" }) } }
        'split'     { Write-GuardLog "Claude's servers see a DIFFERENT IP: $ip (allowed: $($allowed -join ', ')) -> Claude blocked"
                      if ($ev -and $newIP) { Write-Event "Claude مسدود موند — سرور Claude یه IP دیگه می‌بینه: $ip" } }
        'noanswer'  { Write-GuardLog 'exit IP could not be verified (no answer through the VPN) -> Claude blocked'
                      if ($ev -and -not $ep) { Write-Event 'Claude مسدود موند — VPN جواب نمیده' } }
        'novpn'     { Write-GuardLog 'no VPN (no working proxy and no tunnel route) -> Claude blocked'
                      if ($ev -and -not $ep -and $prevWhy -ne 'netchange') { Write-Event 'Claude مسدود موند — VPN وصل نیست' } }
        'noallowed' { Write-GuardLog 'no allowed exit IP set -> Claude blocked (run guard.ps1 -SetIP <ip>)'
                      if ($ev -and -not $ep) { Write-Event 'Claude مسدود موند — IP مجاز تنظیم نشده' } }
    }
}

while ($sync.Run) {
    $now = Get-Date

    # 1) exit IP check
    # Every 1 s while Claude runs or while blocked, every 10 s otherwise, and at once after a change.
    $every = if (-not $sync.ExitOk -or $sync.ClaudeRunning) { 1 } else { 10 }
    if ($sync.CheckNow -or ($now - $lastExit).TotalSeconds -ge $every) {
        $forced = [bool]$sync.TrayAsked; $sync.TrayAsked = $false
        $sync.CheckNow = $false; $lastExit = $now
        $allowed = Get-AllowedExitIPs
        $gen = $sync.NetGen
        if ($graceUntil -and $graceGen -ne $gen) { $graceUntil = $null }   # the network changed (or the PC slept) since then
        if ($allowed.Count -eq 0)      { Set-ExitState $false 'noallowed' $null $allowed }
        elseif (-not $sync.VpnPresent) { Set-ExitState $false 'novpn' $null $allowed }   # never ask outside the VPN
        else {
            # Ask 2 services at once (alternating pairs, so no service is asked too often);
            # if neither answers, ask the other 2 at once. Still nothing -> block (fail closed).
            $pair = $ExitPairs[$round % 2]; $other = $ExitPairs[($round + 1) % 2]; $round++
            if ($graceUntil) {
                # VPN is stuck: ask ALL sources at once with a short timeout, so the moment the VPN works
                # again the exit IP is known within about 1-2 s (and a wrong server is caught at once).
                # The IP services first; Claude's own servers only if none of them answers, so a wrong server
                # is noticed without asking Claude from it.
                $ip = Get-ExitIP $ExitEndpoints 2000
                if (-not $ip -and $sync.NetGen -eq $gen) { $ip = Get-ExitIP $ClaudeTraceEndpoints 2000 }
                $pair = @(); $other = @()
            } else { $ip = Get-ExitIP $pair 1500 }
            if (-not $ip -and $other.Count -gt 0 -and $sync.NetGen -eq $gen) { $ip = Get-ExitIP $other 2500 }
            # Still nothing and Claude is running: ask Claude's own servers too (a different network, and
            # Claude talks to them anyway). Avoids closing Claude when only the IP services are slow.
            if (-not $ip -and -not $graceUntil -and $sync.ClaudeRunning -and $sync.NetGen -eq $gen) {
                $ip = Get-ExitIP $ClaudeTraceEndpoints 2500
                if ($ip) { Write-GuardLog "IP services did not answer; Claude's servers confirmed the exit IP: $ip" }
            }                                                                          # worst case: blocked within about 6.5 s
            if ($sync.NetGen -ne $gen) { $sync.CheckNow = $true; $graceUntil = $null }    # network changed meanwhile: check again
            elseif (-not $ip) {
                # Nobody answered, but the network did NOT change (a real drop or server switch through
                # a proxy/tunnel change is reported by Windows at once and caught by the network watch). This is usually a short
                # VPN hiccup or the internet itself is gone (e.g. phone hotspot paused during a call).
                # Claude's own servers are asked too, over exactly Claude's path: if even they do not
                # answer, nothing of Claude's gets out, so there is nothing to protect by closing it.
                # Keep Claude open and ask every ~1 s (all sources at once) for as long as it takes;
                # the first answer decides: right IP -> carry on, wrong IP -> close at once.
                # (only after this guard has verified the IP itself once: right after a start, unverified = blocked)
                if ($sync.ExitOk -and $sync.ClaudeRunning -and $everOk) {
                    if (-not $graceUntil) {
                        $graceUntil = [DateTime]::MaxValue; $graceStart = Get-Date; $graceGen = $gen; $sync.CheckNow = $true
                        Write-GuardLog 'no answer through the VPN, not even from Claude''s servers (network unchanged, Claude open) -> nothing gets out; Claude stays open, asking every ~1 s'
                    } else { $sync.CheckNow = $true }
                } else { $graceUntil = $null; Set-ExitState $false 'noanswer' $null $allowed }
            }
            elseif ($allowed -notcontains $ip) {
                $graceUntil = $null
                # Already blocked: look again half a second later before calling it "the VPN's IP". While a VPN goes
                # down, the answer can still come over the normal internet, and is then the user's own IP.
                if ($sync.ExitOk) { Set-ExitState $false 'wrong' $ip $allowed }   # was allowed: block at once, the main thread finds out why
                else {
                    Start-Sleep -Milliseconds 500
                    $still = (Get-VpnState).Present
                    if ($sync.NetGen -ne $gen) { $sync.CheckNow = $true }
                    elseif (-not $still) { Set-ExitState $false 'novpn' $null $allowed }
                    else { Set-ExitState $false 'wrong' $ip $allowed }
                }
            }
            else {
                if ($graceUntil) {
                    $secs = [int]((Get-Date) - $graceStart).TotalSeconds; $graceUntil = $null
                    $dur = Format-Span $secs
                    Write-GuardLog "exit IP answered again after $secs s ($ip) -> Claude stays open"
                    Write-Event "Claude باز موند — اینترنت یا VPN $dur قطع بود و با همون IP برگشت ($ip)"
                }
                # Second opinion from Claude's own servers (only while Claude runs, every 5 s)
                $split = $null
                if ($sync.ClaudeRunning -and $sync.ExitOk -and ((Get-Date) - $lastTrace).TotalSeconds -ge 5) {
                    $lastTrace = Get-Date
                    $seen = Get-ExitIP $ClaudeTraceEndpoints 4000
                    if ($seen -and $allowed -notcontains $seen) { $split = $seen }
                }
                if ($sync.NetGen -ne $gen) { $sync.CheckNow = $true }
                elseif ($split) { Set-ExitState $false 'split' $split $allowed }
                else { Set-ExitState $true '' $ip $allowed $gen; $everOk = $true }
            }
        }
        if ($forced) { $sync.ForcedDone = (Get-Date).ToString('o') }   # tells the tray icon "checked again"
        $sync.CheckedAt = [CvgWatch]::AwakeMs()                         # the main thread blocks Claude if this gets old
    }
    Start-Sleep -Milliseconds 100
}
'@

# ---------- background thread: slow housekeeping (firewall rules, looking for Claude programs) ----------
$Housekeeping = @'
param($sync, $LogFile, $IsAdmin, $SharedCode)
. ([scriptblock]::Create($SharedCode))
$global:CvgSync = $sync
$lastFw =[DateTime]::MinValue; $lastSnap = [DateTime]::MinValue; $lastScan = [DateTime]::MinValue; $lastLook = [DateTime]::MinValue
$lockdownOn = $null
$fwGen = -1; $lastDns = [DateTime]::MinValue; $fwPaths = -1; $fwIPs = -1; $lookSeen = ''; $newFiles = $false
$watchOn = $false; try { $watchOn = [CvgWatch]::Start() } catch { }
# Find every Claude program BEFORE the first firewall update. Otherwise the first update (with only the
# default list) would drop the rule of a program found later (e.g. Claude Code) for a few seconds.
try { $f = Find-AnthropicProcesses; $sync.ProcNames = $f.Names; $sync.ExtraPaths = @(@($sync.ExtraPaths) + $f.Paths | Where-Object { $_ } | Sort-Object -Unique); $lastScan = Get-Date } catch { }
# ...and keep every program that already has a rule
try {
    if ([System.IO.File]::Exists($ProgramsFile)) {
        $known = @([System.IO.File]::ReadAllLines($ProgramsFile) | Where-Object { $_ -and (Test-Path $_) })
        $sync.ExtraPaths = @(@($sync.ExtraPaths) + $known | Where-Object { $_ } | Sort-Object -Unique)
    }
} catch { }
while ($sync.Run) {
    $now = Get-Date
    if ($IsAdmin) {
        # 2) lockdown rule follows the exit IP state
        # The watchdog locked Claude while the guard was away (crash, restart, logon): take the lock over again
        if ([System.IO.File]::Exists($WatchdogFlag)) {
            try { [System.IO.File]::Delete($WatchdogFlag) } catch { }
            $lockdownOn = $null
            Write-GuardLog 'the watchdog had locked Claude while the guard was away -> the lock follows the exit IP check again'
        }
        $wantLock = -not ($sync.ExitOk -and $sync.VpnPresent -and $sync.OkGen -eq $sync.NetGen)
        if ($wantLock -ne $lockdownOn) {
            try { Set-Lockdown $wantLock $sync.ExtraPaths; $lockdownOn = $wantLock; Write-GuardLog "lockdown firewall rule: $(if ($wantLock) { 'ON' } else { 'OFF' })" } catch { Write-GuardLog "lockdown error: $($_.Exception.Message)" }
            Write-GuardLog "browser lock: bypass re-applied $([CvgWatch]::Reasserts)x, browser connections ended so far: $([CvgWatch]::Resets)"
            try { if (Clear-BrowserPolicy) { Write-GuardLog 'removed the old Chrome/Edge/Brave URLBlocklist entries (no longer used)' } } catch { Write-GuardLog "browser policy cleanup error: $($_.Exception.Message)" }
        }
        # 3) firewall + DNS rules. Reading the adapters costs about half a second of CPU, so it is done only when
        #    Windows reports an adapter/route change (CvgWatch), when new Claude programs were found, after an
        #    error, or once a minute. The DNS rule is checked once a minute. (Without CvgWatch: every 5 s, as before.)
        $g = if ($watchOn) { [CvgWatch]::Gen } else { -2 }
        $np = @($sync.ExtraPaths).Count
        $since = ($now - $lastFw).TotalSeconds
        # a Claude update puts new program files on the disk: look every 5 s, so they have a rule before they are used
        if (($now - $lastLook).TotalSeconds -ge 5) {
            $lastLook = $now
            try { $look = (Get-ClaudePrograms $sync.ExtraPaths) -join '|'; if ($look -ne $lookSeen) { $lookSeen = $look; $newFiles = $true } } catch { }
        }
        $fwDue = $since -ge 60 -or $np -ne $fwPaths -or $newFiles -or $sync.IPsGen -ne $fwIPs -or
                 ($script:FwSignature -eq '' -and $since -ge 5) -or
                 ((-not $watchOn) -and $since -ge 5) -or
                 ($watchOn -and $g -ne $fwGen -and $since -ge 2)
        if ($fwDue) {
            $fwGen = $g; $fwPaths = $np; $newFiles = $false; $fwIPs = $sync.IPsGen
            $dnsDue = ($now - $lastDns).TotalSeconds -ge 60
            try { Update-Firewall $sync.ExtraPaths -SkipDns:(-not $dnsDue) } catch { Write-GuardLog "firewall error: $($_.Exception.Message)" }
            if ($dnsDue) { $lastDns = Get-Date }
            $lastFw = Get-Date
        }
    }

    # 4) find all Anthropic programs (other install types, Claude Code ...) every 60 s
    if (($now - $lastScan).TotalSeconds -ge 60) {
        try { $f = Find-AnthropicProcesses; $sync.ProcNames = $f.Names; $sync.ExtraPaths = @(@($sync.ExtraPaths) + $f.Paths | Where-Object { $_ } | Sort-Object -Unique) } catch { }
        $lastScan = Get-Date
    }

    # 5) remember Claude's connections while allowed (shown in the log when something drops)
    # (every 10 s: it asks Windows through WMI, which is slow; only used for the technical log)
    if ($sync.ExitOk -and $sync.ClaudeRunning -and ($now - $lastSnap).TotalSeconds -ge 10) {
        try { $sync.Snap = Get-ClaudeConnections (Get-ClaudeProcesses $sync.ProcNames); $sync.SnapTime = Get-Date -Format 'HH:mm:ss.fff' } catch { }
        $lastSnap = Get-Date
    }

    Start-Sleep -Milliseconds 200
}
'@

# ---------- third thread: country, IP history and the "full check" ----------
# Kept apart from the IP checks above, so it can never slow down the protection.
$Insight = @'
param($sync, $LogFile, $IsAdmin, $SharedCode)
. ([scriptblock]::Create($SharedCode))
$HistoryFile = Join-Path $DataDir 'ip-history.log'
$FullFile    = Join-Path $DataDir 'fullcheck.json'
$countries = @{}; $failed = @{}
$nextAddrCheck = (Get-Date).AddSeconds(60)
$lastIP = $null; $lastDay = $null
try {
    if (Test-Path $HistoryFile) {
        $l = Get-Content $HistoryFile -Tail 1 -Encoding UTF8
        if ($l -match '^(\d{4}-\d\d-\d\d) \S+\t(\S+)') { $lastDay = $Matches[1]; $lastIP = $Matches[2] }
    }
} catch { }

function Get-IPCountry($ip) {
    $b = Get-Bodies $CountryEndpoints 3000
    foreach ($u in $CountryEndpoints) { $t = Read-Trace $b[$u]; if ($t -and $t.IP -eq $ip -and $t.Loc -match '^[A-Z]{2}$') { return $t.Loc } }
    return $null
}
# a public IPv6 address on a real network adapter (Wi-Fi, Ethernet...), not on the VPN
function Test-PhysicalIPv6 {
    try {
        foreach ($ni in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($ni.OperationalStatus -ne 'Up' -or $ni.NetworkInterfaceType -eq 'Loopback') { continue }
            if (Test-TunnelNic $ni.Name $ni.Description ([int]$ni.NetworkInterfaceType)) { continue }
            foreach ($a in $ni.GetIPProperties().UnicastAddresses) {
                $x = $a.Address
                if ($x.AddressFamily -eq 'InterNetworkV6' -and -not $x.IsIPv6LinkLocal -and -not $x.IsIPv6SiteLocal -and -not $x.IsIPv6Teredo -and (($x.GetAddressBytes()[0] -band 0xE0) -eq 0x20)) { return $true }
            }
        }
    } catch { }
    return $false
}

function Invoke-FullCheck {
    $gen = $sync.NetGen
    $st = Get-VpnState
    $allowed = @(Get-AllowedExitIPs)
    $r = [ordered]@{
        time = (Get-Date).ToString('o'); admin = [bool]$IsAdmin
        vpn = [bool]$st.Present; proxyOn = [bool]$st.Proxy.On; proxy = ([string]$st.Proxy.Text -replace ' \(.*$', '')
        tunnel = [bool]$st.Route.Tunnel; route = [string]$st.Route.Name
        allowed = $allowed; services = @(); claudeAsked = $false; claude = @(); country = $null; countryIP = $null
    }
    if ($st.Present) {
        # 4 separate "what is my IP" services + Cloudflare's country answer, all at once
        $b = Get-Bodies (@($ExitEndpoints) + @($CountryEndpoints)) 5000
        $r.services = @(foreach ($u in $ExitEndpoints) { [ordered]@{ name = ([uri]$u).Host; ip = (Read-PlainIP $b[$u]) } })
        foreach ($u in $CountryEndpoints) { $t = Read-Trace $b[$u]; if ($t -and $t.Loc) { $r.country = $t.Loc; $r.countryIP = $t.IP; break } }
        # Claude's own servers are asked ONLY when every answer above is an allowed IP,
        # so this check itself never shows Claude a wrong IP.
        $ips = @($r.services | ForEach-Object { $_.ip } | Where-Object { $_ } | Sort-Object -Unique)
        if ($ips.Count -gt 0 -and @($ips | Where-Object { $allowed -notcontains $_ }).Count -eq 0 -and $sync.NetGen -eq $gen -and $sync.VpnPresent) {
            $r.claudeAsked = $true
            $b2 = Get-Bodies $ClaudeTraceEndpoints 5000
            $r.claude = @(foreach ($u in $ClaudeTraceEndpoints) { $t = Read-Trace $b2[$u]; [ordered]@{ name = ([uri]$u).Host; ip = $t.IP; loc = $t.Loc } })
        }
    }
    $r.netChanged = ($sync.NetGen -ne $gen)
    $rules = @(Get-NetFirewallRule -DisplayName 'ClaudeVpnGuard-*' -ErrorAction SilentlyContinue | Where-Object { "$($_.Enabled)" -eq 'True' })
    $r.fwPrograms = @($rules | Where-Object { $_.DisplayName -match '^ClaudeVpnGuard-Block-\d+$' }).Count
    $r.fwSites = (@($rules | Where-Object { $_.DisplayName -eq 'ClaudeVpnGuard-Block-AnthropicIPs' }).Count -gt 0)
    $r.dns = @(Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq 'ClaudeVpnGuard' }).Count
    $r.ipv6 = Test-PhysicalIPv6
    # the backup watchdog (SYSTEM task) and the admin-only settings folder
    $r.watchdog = $null
    try { $r.watchdog = ("$((Get-ScheduledTask -TaskName 'ClaudeVpnGuardWatchdog' -ErrorAction Stop).State)" -eq 'Running') } catch { $r.watchdog = $false }
    $r.configLocked = $null
    try {
        # locked = normal users (and everyone) have no right to write, delete or re-permission anything in it
        $weak = 'S-1-5-32-545', 'S-1-5-11', 'S-1-1-0', 'S-1-5-4'
        $mask = 2 -bor 4 -bor 0x40 -bor 0x10000 -bor 0x40000 -bor 0x80000   # write/append, delete child, delete, change permissions, take ownership
        $open = @((Get-Acl $ConfigDir).Access | Where-Object {
            $_.AccessControlType -eq 'Allow' -and ([int]$_.FileSystemRights -band $mask) -and
            ($weak -contains $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value) })
        $r.configLocked = ($open.Count -eq 0)
    } catch { }
    $r.claudeRunning = [bool]$sync.ClaudeRunning
    $r.allowedNow = [bool]($sync.ExitOk -and $sync.VpnPresent)
    $r.why = [string]$sync.Why
    try { [System.IO.File]::WriteAllText("$FullFile.tmp", ($r | ConvertTo-Json -Depth 5 -Compress), [System.Text.Encoding]::UTF8); Move-Item "$FullFile.tmp" $FullFile -Force } catch { }
    Write-GuardLog "full check done (asked from the tray icon): vpn=$($r.vpn) services=$(($r.services | ForEach-Object { $_.ip }) -join ',') claudeAsked=$($r.claudeAsked) country=$($r.country)"
}

$started = Get-Date; $lastTrayCheck = Get-Date; $trayMissing = 0
$TrayClosedFlag = Join-Path $DataDir 'tray-closed.flag'
while ($sync.Run) {
    try {
        if ($sync.RecheckCountry) {   # "check IP again" from the tray: ask the country again too
            $sync.RecheckCountry = $false; $countries.Clear(); $failed.Clear(); $sync.TraceSeen = ''; $sync.Country = ''
        }
        # The shield next to the clock comes back by itself if it was closed by mistake (not by the user).
        if (((Get-Date) - $started).TotalSeconds -ge 45 -and ((Get-Date) - $lastTrayCheck).TotalSeconds -ge 15) {
            $lastTrayCheck = Get-Date
            if (Test-Path $TrayClosedFlag) { $trayMissing = 0 }
            # the shield holds the mutex "Local\ClaudeVpnGuardTray" while it runs (much cheaper than asking WMI)
            # (only if that says "missing" is WMI asked, to be sure)
            elseif (-not (& { $m = $null; $ok = $false; try { $ok = [System.Threading.Mutex]::TryOpenExisting('Local\ClaudeVpnGuardTray', [ref]$m) } catch { }; if ($m) { $m.Dispose() }; $ok }) -and
                    @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'tray-icon\.ps1' }).Count -eq 0) {
                $trayMissing++
                if ($trayMissing -ge 2) {
                    $trayMissing = 0
                    try { Start-ScheduledTask -TaskName 'ClaudeVpnGuardTray' -ErrorAction Stop; Write-GuardLog 'tray icon was not running -> started again' } catch { }
                }
            } else { $trayMissing = 0 }
        }
        # country: Claude's own answer first (when Claude runs), otherwise Cloudflare's
        $ts = [string]$sync.TraceSeen
        if ($ts -match '^(.+)\|([A-Z]{2})$') { $countries[$Matches[1]] = $Matches[2] }
        $ip = [string]$sync.ExitIP; $why = [string]$sync.Why
        if ($ip -and $sync.VpnPresent -and ($why -eq '' -or $why -eq 'wrong' -or $why -eq 'split')) {
            if (-not $countries.ContainsKey($ip) -and (-not $failed.ContainsKey($ip) -or ((Get-Date) - $failed[$ip]).TotalSeconds -ge 60)) {
                $gen = $sync.NetGen
                $loc = Get-IPCountry $ip
                if ($loc -and $sync.NetGen -eq $gen) { $countries[$ip] = $loc } else { $failed[$ip] = Get-Date }
            }
            $loc = $countries[$ip]
            if ($why -eq '' -and $sync.ExitOk -and $loc) { $sync.Country = "$ip|$loc" }
            # history: one line when the exit IP changes, and one a day (for the weekly summary)
            $day = (Get-Date).ToString('yyyy-MM-dd')
            if (($ip -ne $lastIP -or $day -ne $lastDay) -and ($loc -or $failed.ContainsKey($ip))) {
                $state = if ($why -eq '') { 'ok' } else { 'wrong' }
                Write-LogLine $HistoryFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`t$ip`t$(if ($loc) { $loc } else { '-' })`t$state"
                $lastIP = $ip; $lastDay = $day
            }
        }
        if ($sync.FullCheck) { $sync.FullCheck = $false; Invoke-FullCheck }
        # hourly: new Claude server addresses (the other threads then renew their rules, see IPsGen)
        if ($IsAdmin -and $sync.ExitOk -and $sync.VpnPresent -and (Get-Date) -ge $nextAddrCheck) {
            $nextAddrCheck = (Get-Date).AddHours(1)
            if (Update-ClaudeIPs) { $sync.IPsGen = $sync.IPsGen + 1 }
        }
    } catch { Write-GuardLog "insight error: $($_.Exception.Message)" }
    Start-Sleep -Milliseconds 500
}
'@

# Data (settings + logs): next to the scripts, except when installed under Program Files
# (scripts there are admin-only; data goes to ProgramData, writable by the tray icon)
$GuardDataDir = if ($env:ProgramFiles -and $PSScriptRoot -like "$env:ProgramFiles\*") { Join-Path $env:ProgramData 'ClaudeVpnGuard' } else { $PSScriptRoot }
if (-not (Test-Path $GuardDataDir)) { New-Item -ItemType Directory -Path $GuardDataDir -Force | Out-Null }
$LogFile = Join-Path $GuardDataDir 'guard.log'
. ([scriptblock]::Create($Shared))
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
# Changing settings needs admin (the config folder is admin-only): say so clearly instead of failing quietly
if (($SetIP -or $AllowCurrentIP -or $FirewallOnce) -and -not $isAdmin) { 'Needs Administrator (run it elevated).'; exit 2 }
if ($isAdmin -and -not $Check -and -not $DryRun) {
    try { Protect-ConfigDir } catch { Write-GuardLog "config folder protection error: $($_.Exception.Message)" }
}

# ---------- one-shot commands ----------
if ($Handover) {
    if (-not $isAdmin) { 'Needs Administrator (run it elevated).'; exit 2 }
    $st = Get-VpnState; $ip = if ($st.Present) { Get-ExitIP } else { $null }
    if ($ip -and (Get-AllowedExitIPs) -contains $ip -and (Get-VpnState).Key -eq $st.Key) { Write-Handover $st.Key $ip; "verified: $ip"; exit 0 }
    'not verified'; exit 1
}
if ($Check) {
    $st = Get-VpnState
    $allowed = Get-AllowedExitIPs
    $ip = if ($st.Present) { Get-ExitIP } else { $null }
    $ok = $st.Present -and $ip -and ($allowed -contains $ip)
    "VPN found       : $($st.Present)"
    "System proxy    : $($st.Proxy.Text)"
    "Claude route via: $($st.Route.Name) $(if ($st.Route.Tunnel) { '(VPN tunnel)' } else { '(normal network)' })"
    "Exit IP         : $(if ($ip) { $ip } elseif ($st.Present) { 'no answer' } else { 'not checked (no VPN)' })"
    "Allowed IP(s)   : $(if ($allowed) { $allowed -join ', ' } else { 'NOT SET' })"
    "Claude allowed  : $ok"
    "Claude processes: $(@(Get-ClaudeProcesses @('claude')).Count)"
    exit ([int](-not $ok))
}

if ($SetIP) {
    $list = @($SetIP -split '[,; ]+' | Where-Object { $_ })
    if ($list.Count -eq 0) { 'No IP given.'; exit 1 }
    foreach ($x in $list) { $t = $null; if (-not [System.Net.IPAddress]::TryParse($x, [ref]$t) -or $x -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { "Not a valid IP: $x"; exit 1 } }
    $list = @($list | Select-Object -Unique); $before = @(Get-AllowedExitIPs)
    try { Save-AllowedExitIPs $list } catch { "Could not save: $($_.Exception.Message)"; exit 1 }
    Write-GuardLog "allowed exit IP(s) set by user: $($list -join ', ') (before: $($before -join ', '))"
    $diff = @()   # what exactly changed, for the report
    if ($before.Count) {
        $plus = @($list | Where-Object { $before -notcontains $_ }); $minus = @($before | Where-Object { $list -notcontains $_ })
        if ($plus.Count) { $diff += "اضافه شد: $($plus -join '، ')" }; if ($minus.Count) { $diff += "حذف شد: $($minus -join '، ')" }
    }
    Write-Event "IP مجاز عوض شد: $($list -join '، ')$(if ($diff.Count) { " ($($diff -join '؛ '))" })"
    "Allowed exit IP(s): $($list -join ', ')"
    exit 0
}

if ($AllowCurrentIP) {
    $st = Get-VpnState
    if (-not $st.Present) { 'No VPN found (no working proxy and no tunnel route).'; exit 1 }
    $ip = Get-ExitIP
    if (-not $ip) { 'Could not get the exit IP through the VPN.'; exit 1 }
    if ((Get-AllowedExitIPs) -contains $ip) { "Already allowed: $ip"; exit 0 }
    Add-Content -Path $AllowedExitFile -Value $ip
    Write-GuardLog "exit IP added to allowed list by user: $ip"
    Write-Event "IP مجاز اضافه شد: $ip"
    "Allowed: $ip"
    exit 0
}

if ($DryRun) {
    $f = Find-AnthropicProcesses
    # plus every program that already has a rule (programs.txt): the same list the guard uses, even when it is not running now
    $known = @(); try { if ([System.IO.File]::Exists($ProgramsFile)) { $known = @([System.IO.File]::ReadAllLines($ProgramsFile) | Where-Object { $_ -and (Test-Path $_) }) } } catch { }
    $w = Update-Firewall (@(@($f.Paths) + $known | Where-Object { $_ } | Sort-Object -Unique)) -WhatIf
    "Claude programs blocked outside the VPN:"; $w.Programs | ForEach-Object { "  $_" }
    "Blocked on adapters (not VPN):"; $w.Interfaces | ForEach-Object { "  $_" }
    "Claude server addresses blocked outside the VPN:"; "  $($w.IPs -join ', ')"
    "Watched process names: $($f.Names -join ', ')"
    exit 0
}

if ($FirewallOnce) { $f = Find-AnthropicProcesses; Update-Firewall $f.Paths; exit 0 }

# ---------- guard ----------
$mutex = New-Object System.Threading.Mutex($false, 'Global\ClaudeVpnGuard')
if (-not $mutex.WaitOne(10000)) { exit 0 }
# tell the watchdog at once that the guard is here (the first status write is a few seconds away)
function Send-Heartbeat { if ($isAdmin) { try { [System.IO.File]::WriteAllText($HeartbeatFile, (Get-Date).ToString('o')) } catch { } } }
Send-Heartbeat
if ($isAdmin) { try { [System.IO.File]::WriteAllText($GuardUserFile, [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) } catch { } }

if (-not $isAdmin) { Write-GuardLog 'WARNING: not elevated - firewall rules cannot be changed' }

$st = Get-VpnState
# Start BLOCKED until the exit IP is verified (unless the guard before this one verified it seconds ago)
$handed = if ($isAdmin -and $st.Present) { Read-Handover $st.Key } else { $null }
if ($isAdmin) { Initialize-FastLock; if ($handed) { Unlock-Fast } else { Lock-Fast } }
$sync = [hashtable]::Synchronized(@{
    Run = $true; VpnPresent = $st.Present; NetGen = 0; OkGen = 0; CheckNow = $true; IPsGen = 0; CheckedAt = [CvgWatch]::AwakeMs()
    ExitOk = [bool]$handed; ExitIP = $handed; LastOkIP = $handed; Why = $(if ($handed) { '' } else { 'netchange' }); ClaudeRunning = $false
    ProcNames = @('claude'); ExtraPaths = @(); Snap = @(); SnapTime = $null
    TraceSeen = ''; Country = ''; FullCheck = $false; TrayAsked = $false; ForcedDone = ''; RecheckCountry = $false
})
$bg0 = [powershell]::Create()
[void]$bg0.AddScript($Checker).AddArgument($sync).AddArgument($LogFile).AddArgument($isAdmin).AddArgument($Shared)
$bg0Handle = $bg0.BeginInvoke()
$bg = [powershell]::Create()
[void]$bg.AddScript($Housekeeping).AddArgument($sync).AddArgument($LogFile).AddArgument($isAdmin).AddArgument($Shared)
$bgHandle = $bg.BeginInvoke()
$bg2 = [powershell]::Create()
[void]$bg2.AddScript($Insight).AddArgument($sync).AddArgument($LogFile).AddArgument($isAdmin).AddArgument($Shared)
$bg2Handle = $bg2.BeginInvoke()
Write-GuardLog "guard v2 started (check every $IntervalMs ms, admin=$isAdmin, allowed exit IP: $((Get-AllowedExitIPs) -join ', ')); $(if ($handed) { "exit IP $handed was verified by the guard before this one" } else { 'blocked until the exit IP is verified' })"
Write-Event "نگهبان روشن شد — IP مجاز: $((Get-AllowedExitIPs) -join '، ')"

$self = $MyInvocation.MyCommand.Path
$selfTime = (Get-Item $self).LastWriteTimeUtc
$lastSelf = Get-Date
$lastKey = $st.Key
$lastOkAt = Get-Date; $lastOkAwake = [CvgWatch]::AwakeMs()
$wasAllowed = [bool]$handed
$hadClaude = $false
$lastSlept = [CvgWatch]::SleptMs(); $okSlept = $lastSlept; $cause = ''; $ipsSeen = 0
# record of the current block (for the one-line summary when it ends)
function New-Episode($at) { @{ Start = $at; Slept = [CvgWatch]::SleptMs(); Seen = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)); IPs = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)) } }
$blockedAt = $null; $lastKill = ''; $sync.Ep = $(if ($handed) { $null } else { New-Episode (Get-Date) })
function Restart-Guard {
    $sync.Run = $false
    Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$self`""
    $mutex.ReleaseMutex(); [Environment]::Exit(0)
}
# Status file for the tray icon (tray-icon.ps1), and a flag file the tray uses to ask "check now"
$StatusFile = Join-Path $DataDir 'status.json'
$CheckFlag  = Join-Path $DataDir 'check-now.flag'
$FullFlag   = Join-Path $DataDir 'full-check.flag'
$lastStatus = ''; $lastStatusAt = [DateTime]::MinValue
# Cheap change detection (see CvgWatch): the full network check runs only when the proxy setting or an
# adapter/route/address changes, and at least once a second (that also notices a VPN proxy that stopped).
$watchOn = $false; try { $watchOn = [CvgWatch]::Start() } catch { }
if (-not $watchOn) { Write-GuardLog 'change notifications not available -> full network check every round (more CPU)' }
$lastSig = ''; $lastFull = [DateTime]::MinValue
$procs = @(); $lastProcs = [DateTime]::MinValue
$first = $true; $lastLockTest = Get-Date


while ($true) {
    $now = Get-Date
    # read the cheap signature FIRST, then the state: a change in between is still seen on the next round
    $sig = if ($watchOn) { "$([CvgWatch]::ProxySig())#$([CvgWatch]::Gen)" } else { '' }
    if (-not $watchOn -or $sig -ne $lastSig -or ($now - $lastFull).TotalMilliseconds -ge 1000) {
        $st = Get-VpnState; $lastSig = $sig; $lastFull = $now
    }
    $sync.VpnPresent = $st.Present
    # The PC was asleep: anything may have changed meanwhile, also without a visible network change -> check again
    $slept = [CvgWatch]::SleptMs()
    if ($slept - $lastSlept -gt 2000) {
        Write-GuardLog "the PC woke up after $([int](($slept - $lastSlept) / 1000)) s of sleep -> blocked until the exit IP is verified again"
        $sync.NetGen = $sync.NetGen + 1
        $sync.ExitOk = $false; $sync.Why = 'netchange'; $sync.CheckNow = $true; $sync.CheckedAt = [CvgWatch]::AwakeMs()
        $cause = 'wake'
    }
    $lastSlept = $slept
    # No fresh answer from the IP checker (it should answer every 1-10 s): "allowed" is not trusted any more
    $stale = [CvgWatch]::AwakeMs() - $sync.CheckedAt
    if ($sync.ExitOk -and $stale -gt $(if ($sync.ClaudeRunning) { 20000 } else { 40000 })) {
        Write-GuardLog "no fresh exit IP check for $([int]($stale / 1000)) s -> blocked"
        $sync.NetGen = $sync.NetGen + 1; $sync.ExitOk = $false; $sync.Why = 'netchange'; $sync.CheckNow = $true; $cause = 'stale'
    }
    if ($stale -gt 90000) { Write-GuardLog 'the exit IP checker does not answer any more -> restarting the guard'; Restart-Guard }
    if ($isAdmin -and $sync.IPsGen -ne $ipsSeen) { $ipsSeen = $sync.IPsGen; Initialize-FastLock }   # new Claude addresses
    if ([System.IO.File]::Exists($CheckFlag)) {
        try { [System.IO.File]::Delete($CheckFlag) } catch { }
        $sync.CheckNow = $true; $sync.TrayAsked = $true; $sync.RecheckCountry = $true; Write-GuardLog 'check requested from the tray icon'
    }
    if ([System.IO.File]::Exists($FullFlag)) {
        try { [System.IO.File]::Delete($FullFlag) } catch { }
        $sync.FullCheck = $true
    }

    # Any network change -> block at once until the exit IP is verified again
    if ($st.Key -ne $lastKey) {
        $sync.NetGen = $sync.NetGen + 1
        $sync.ExitOk = $false; $sync.Why = 'netchange'; $sync.CheckNow = $true
        Write-GuardLog "network changed: [$lastKey] -> [$($st.Key)]"
        $lastKey = $st.Key
    }

    $allowedNow = $st.Present -and $sync.ExitOk -and $sync.OkGen -eq $sync.NetGen
    # Claude programs: looked up twice a second, and at once when Claude has just become blocked.
    # (While blocked, the firewall lockdown already cuts Claude off; closing it is the second layer.)
    $fresh = $false; $killedN = 0
    if ((-not $allowedNow -and $wasAllowed) -or ($now - $lastProcs).TotalMilliseconds -ge 500) {
        $procs = @(Get-ClaudeProcesses $sync.ProcNames); $lastProcs = $now; $fresh = $true
        $sync.ClaudeRunning = $procs.Count -gt 0
    }

    if (-not $allowedNow) {
        # At the same time: end the Claude programs (background, all at once) and cut the network (firewall + browsers)
        if ($fresh -and $procs.Count -gt 0) { $kn = @($procs | ForEach-Object { try { $_.ProcessName } catch { } } | Sort-Object -Unique) -join ', '; [CvgWatch]::KillAsync([int[]]@($procs | ForEach-Object { $_.Id })) }
        if ($wasAllowed -and $isAdmin) {
            Send-Heartbeat
            $lf = [CvgWatch]::AwakeMs(); Lock-Fast
            Write-GuardLog "instant lock: firewall + browsers in $([CvgWatch]::AwakeMs() - $lf) ms (browser connections ended so far: $([CvgWatch]::Resets))"
            Send-Heartbeat
        }
        if ($fresh -and $procs.Count -gt 0) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            $killedN = $procs.Count
            Write-GuardLog "Claude blocked -> killed $($procs.Count) process(es): $kn"
            $procs = @(); $sync.ClaudeRunning = $false
            $lastKill = (Get-Date).ToString('o')   # the tray tells the user why Claude was closed
        }
        if ($wasAllowed) {
            $blockedAt = Get-Date
            $gapMs = [CvgWatch]::AwakeMs() - $lastOkAwake          # without the time the PC was asleep
            if ([CvgWatch]::SleptMs() - $okSlept -gt 2000) { $cause = 'wake' }
            if ($sync.Why -eq 'wrong') {
                # the VPN may just be going down: then that was the user's own IP, not "another server"
                $st = Get-VpnState
                if (-not $st.Present) { $sync.Why = 'novpn'; $sync.ExitIP = $null }
            }
            $snap = @($sync.Snap | Where-Object { $_ })
            Write-GuardLog "BLOCKED (last OK check: $($lastOkAt.ToString('HH:mm:ss.fff')), so the change happened at most $gapMs ms before)"
            Write-GuardLog "  Claude connections at $($sync.SnapTime) (last snapshot while allowed): $($snap.Count)"
            $snap | ForEach-Object { Write-GuardLog "    $_" }
            $reason = if ($cause -eq 'wake') { 'کامپیوتر رفت توی حالت خواب' }
                      elseif ($cause -eq 'stale') { 'چک IP جواب نداد' }
                      elseif (-not $st.Present -or $sync.Why -eq 'novpn') { 'VPN قطع شد' }
                      elseif ($sync.Why -eq 'wrong' -and $sync.ExitIP -eq $sync.LastOkIP) { "این IP از لیست مجاز حذف شده ($($sync.ExitIP))" }   # same server, the user changed the list
                      elseif ($sync.Why -eq 'wrong') { "IP خود VPN عوض شد ($($sync.ExitIP))" }
                      elseif ($sync.Why -eq 'split') { "سرور Claude یه IP دیگه می‌بینه ($($sync.ExitIP))" }
                      elseif ($sync.Why -eq 'noanswer') { 'VPN جواب نمیده' }
                      elseif ($sync.Why -eq 'noallowed') { 'IP مجاز تنظیم نشده' }
                      else { 'شبکه یا سرور VPN عوض شد' }
            $killed = if ($killedN -gt 0) { "Claude بسته شد — {0} ($killedN برنامه، در $gapMs میلی‌ثانیه)" } else { 'Claude مسدود شد — {0}' }
            Write-Event ($killed -f $reason)
            $cause = ''
            $ep = New-Episode $blockedAt
            if ($sync.ExitIP -and ($sync.Why -eq 'wrong' -or $sync.Why -eq 'split')) { [void]$ep.IPs.Add([string]$sync.ExitIP) }
            $sync.Ep = $ep
        }
        elseif ($killedN -gt 0 -and $first) { Write-Event "Claude بسته شد — نگهبان تازه روشن شد و هنوز IP رو تأیید نکرده بود ($killedN برنامه)" }
        # still blocked: make sure the lock is really on (every 5 s)
        if ($isAdmin -and ($now - $lastLockTest).TotalSeconds -ge 5) {
            $lastLockTest = $now
            $on = $false; try { $on = [bool]$script:FastFw.Rules.Item($FastLockName).Enabled } catch { }
            if (-not $on) { Write-GuardLog 'the fast lock was not on -> switched on again'; Lock-Fast }
        }
        $first = $false
    } else {
        $first = $false
        $lastOkAt = Get-Date; $lastOkAwake = [CvgWatch]::AwakeMs(); $okSlept = [CvgWatch]::SleptMs(); $cause = ''
        if (-not $wasAllowed) {
            if ($isAdmin) { Unlock-Fast }
            Write-GuardLog 'Claude allowed again'
            $ep = $sync.Ep; $sync.Ep = $null
            $secs = if ($ep) { ((Get-Date) - $ep.Start).TotalSeconds } else { 0 }
            $sl = if ($ep) { ([CvgWatch]::SleptMs() - $ep.Slept) / 1000 } else { 0 }
            $dur = Format-Span $secs
            if ($sl -ge 5) { $dur += " (کامپیوتر $(Format-Span ([Math]::Min($sl, $secs))) از این مدت خواب بود)" }   # lid closed, sleep, hibernate
            $more = if ($ep -and $ep.Seen.Count -gt 0) { "؛ در این مدت: $(@($ep.Seen) -join '، ')" } else { '' }
            Write-Event "Claude آزاد شد — IP درسته ($($sync.ExitIP))؛ مدت مسدودی: $dur$more"
        }
        # Claude just started -> verify the exit IP right now
        if ($procs.Count -gt 0 -and -not $hadClaude) { $sync.CheckNow = $true }
        if (((Get-Date) - $lastSelf).TotalSeconds -ge 5) {
            $lastSelf = Get-Date
            # nothing of an earlier lock may stay behind (e.g. set by the watchdog in the very moment the guard came back)
            if ($isAdmin) { try { [CvgWatch]::SetBlocked($false, $BypassHosts, $BrowserNames) } catch { } }
            if ((Get-Item $self).LastWriteTimeUtc -ne $selfTime) {
                Write-GuardLog 'guard.ps1 changed -> reloading'
                if ($isAdmin) { Write-Handover $st.Key $sync.ExitIP }
                Restart-Guard
            }
        }
    }
    $hadClaude = $procs.Count -gt 0
    $wasAllowed = $allowedNow

    # status for the tray icon: on every change, and at least every 2 s (so the tray knows the guard is alive)
    $why = if ($allowedNow) { 'ok' } elseif (-not $st.Present) { 'novpn' } else { [string]$sync.Why }
    $cty = [string]$sync.Country
    $country = if ($sync.ExitIP -and $cty.StartsWith("$($sync.ExitIP)|")) { $cty.Substring($cty.IndexOf('|') + 1) } else { '' }
    $key = "$allowedNow|$why|$($sync.ExitIP)|$($sync.ClaudeRunning)|$country|$($sync.ForcedDone)|$lastKill"
    if ($key -ne $lastStatus -or ((Get-Date) - $lastStatusAt).TotalSeconds -ge 2) {
        $lastStatus = $key; $lastStatusAt = Get-Date
        $obj = [ordered]@{ allowed = [bool]$allowedNow; why = $why; exitIP = [string]$sync.ExitIP; country = $country; forcedDone = [string]$sync.ForcedDone
                           allowedIPs = @(Get-AllowedExitIPs); claudeRunning = [bool]$sync.ClaudeRunning; killedAt = $lastKill
                           time = (Get-Date).ToString('o') }
        # File.Replace swaps the file in one step, so the tray never finds it missing or half written
        try {
            [System.IO.File]::WriteAllText("$StatusFile.tmp", ($obj | ConvertTo-Json -Compress))
            if ([System.IO.File]::Exists($StatusFile)) {
                # [NullString]: a plain $null would become "" and fail. If the swap fails anyway, fall back to the old way.
                try { [System.IO.File]::Replace("$StatusFile.tmp", $StatusFile, [NullString]::Value) } catch { Move-Item "$StatusFile.tmp" $StatusFile -Force }
            }
            else { [System.IO.File]::Move("$StatusFile.tmp", $StatusFile) }
        } catch { $lastStatusAt = [DateTime]::MinValue }   # try again on the next round (100 ms)
        # "still alive" for the watchdog (admin-only folder, so no other program can fake it)
        Send-Heartbeat

    }
    Start-Sleep -Milliseconds $IntervalMs
}
