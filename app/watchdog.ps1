# Claude VPN Guard - watchdog. Runs as SYSTEM from Windows start (task "ClaudeVpnGuardWatchdog").
# The guard (guard.ps1) writes config\heartbeat every 2 s. If it stops doing that for 6 s (crashed, ended,
# the user logged off, or Windows just started), the watchdog blocks Claude ("fail closed"):
#   1) firewall: Claude's programs and servers are blocked on ALL network adapters,
#   2) browsers: Claude's sites go on the proxy bypass list (so they run into that firewall block) and the open
#      connections of browsers and Claude to the VPN app are ended,
#   3) if the guard is still not back 15 s after its last sign of life, Claude's programs are closed.
# It never opens anything: the guard removes this lock itself once it is back and has checked the exit IP again.
# Uses almost no CPU (one file time check a second).
param([string]$TestDir)      # tests only: other data folder, a firewall that is not touched (see Lock-Claude)
$ErrorActionPreference = 'SilentlyContinue'
$DataDir    = if ($TestDir) { $TestDir } else { Join-Path $env:ProgramData 'ClaudeVpnGuard' }
$ConfigDir  = Join-Path $DataDir 'config'           # admin-only (see Protect-ConfigDir in guard.ps1)
$Heartbeat  = Join-Path $ConfigDir 'heartbeat'
$Programs   = Join-Path $ConfigDir 'programs.txt'
$Learned    = Join-Path $ConfigDir 'learned-ips.txt'
$GuardUser  = Join-Path $ConfigDir 'guard-user.txt'  # SID of the user the guard protects
$Flag       = Join-Path $ConfigDir 'watchdog-lock.flag'
$LogFile    = Join-Path $DataDir 'guard.log'
$EventsFile = Join-Path $DataDir 'events.log'
$Prefix     = 'ClaudeVpnGuard-Lockdown'   # same rules the guard uses while the exit IP is not verified
$ClaudeIPs  = @('160.79.104.0/21', '2607:6bc0::/48', '34.36.57.103', '34.120.108.227', '35.190.46.17', '2600:1901:0:b25e::', '34.50.145.103')
$BypassHosts = @(foreach ($d in 'claude.ai', 'claude.com', 'anthropic.com', 'claudeusercontent.com', 'claudemcpcontent.com') { $d; "*.$d" })
$BrowserNames = 'chrome', 'msedge', 'brave', 'firefox', 'opera', 'vivaldi', 'claude'
$StaleSec   = 6     # the guard writes every 2 s
$CloseSec   = 15    # no guard for this long: close Claude too

function Write-Line($file, $line) { try { [System.IO.File]::AppendAllText($file, $line + "`r`n", [System.Text.Encoding]::UTF8) } catch { } }
function Write-Log($msg) { Write-Line $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')  [watchdog] $msg" }

# Ends the open connections of the given programs to the VPN app on this PC (same method as in guard.ps1)
Add-Type -TypeDefinition @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class CvgWd {
    [DllImport("iphlpapi.dll")] static extern int GetExtendedTcpTable(IntPtr table, ref int size, bool order, int af, int tableClass, int reserved);
    [DllImport("iphlpapi.dll")] static extern int SetTcpEntry(int[] row);
    static readonly string[] core = { "xray", "v2ray", "sing-box", "singbox", "clash", "mihomo", "happ", "hiddify", "nekoray", "nekobox", "v2rayn", "outline", "amnezia", "tun2socks", "wireproxy" };
    static int Port(int raw) { return ((raw & 0xFF) << 8) | ((raw >> 8) & 0xFF); }
    // count only = true: only counts what it would end (tests)
    public static int Reset(int[] pids, int proxyPort, bool countOnly) {
        int size = 0; GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);
        size += 8192; IntPtr buf = Marshal.AllocHGlobal(size); int done = 0;
        try {
            if (GetExtendedTcpTable(buf, ref size, false, 2, 5, 0) != 0) return -1;
            int n = Marshal.ReadInt32(buf); var ports = new HashSet<int>(); if (proxyPort > 0) ports.Add(proxyPort);
            var names = new Dictionary<int, string>();
            for (int i = 0; i < n; i++) {
                IntPtr r = new IntPtr(buf.ToInt64() + 4 + i * 24); if (Marshal.ReadInt32(r) != 2) continue;
                int pid = Marshal.ReadInt32(r, 20); string nm;
                if (!names.TryGetValue(pid, out nm)) { try { nm = System.Diagnostics.Process.GetProcessById(pid).ProcessName.ToLowerInvariant(); } catch { nm = ""; } names[pid] = nm; }
                foreach (var c in core) if (nm.Contains(c)) { ports.Add(Port(Marshal.ReadInt32(r, 8))); break; }
            }
            for (int i = 0; i < n; i++) {
                IntPtr r = new IntPtr(buf.ToInt64() + 4 + i * 24);
                int la = Marshal.ReadInt32(r, 4), lp = Marshal.ReadInt32(r, 8), ra = Marshal.ReadInt32(r, 12), rp = Marshal.ReadInt32(r, 16);
                if (Marshal.ReadInt32(r) != 5 || (ra & 0xFF) != 127 || !ports.Contains(Port(rp)) || Array.IndexOf(pids, Marshal.ReadInt32(r, 20)) < 0) continue;
                if (countOnly || SetTcpEntry(new int[] { 12, la, lp, ra, rp }) == 0) done++;
            }
        } finally { Marshal.FreeHGlobal(buf); }
        return done;
    }
}
"@

function Get-ClaudeFiles { @(Get-Content $Programs | ForEach-Object { $_.Trim() } | Where-Object { $_ -and (Test-Path $_) }) }

function Lock-Claude {
    # the new rules first, then the old ones away: no gap
    $old = @(Get-NetFirewallRule -DisplayName "$Prefix*")
    $ips = @($ClaudeIPs) + @(Get-Content $Learned | ForEach-Object { $_.Trim() } | Where-Object { $t = $null; $_ -and [System.Net.IPAddress]::TryParse(($_ -split '/')[0], [ref]$t) })
    New-NetFirewallRule -DisplayName "$Prefix-IPs" -Description 'Claude websites blocked: the guard is not answering (watchdog)' -Direction Outbound -Action Block -RemoteAddress @($ips | Sort-Object -Unique) -Profile Any | Out-Null
    $i = 0
    $progs = Get-ClaudeFiles
    foreach ($p in $progs) {
        $i++
        New-NetFirewallRule -DisplayName "$Prefix-$i" -Description 'Claude blocked: the guard is not answering (watchdog)' -Direction Outbound -Action Block -Program $p -Profile Any | Out-Null
    }
    if ($old.Count -gt 0) { $old | Remove-NetFirewallRule }
    try { [System.IO.File]::WriteAllText($Flag, (Get-Date).ToString('o')) } catch { }
    return $progs.Count
}

# The guarded user's own proxy settings (HKEY_USERS\<SID>); $null when that user is not signed in
function Get-UserSettingsKey {
    $sid = ([System.IO.File]::ReadAllText($GuardUser)).Trim()
    if ($sid -notmatch '^S-1-5-21-[\d-]+$' -and $sid -notmatch '^S-1-12-1-[\d-]+$') { return $null }
    $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    if (Test-Path $k) { return $k }
    return $null
}
# Claude's sites on the bypass list + end open connections. Repeated every second while locked. Returns the number ended.
function Lock-Browsers {
    $port = 0
    $k = Get-UserSettingsKey
    if ($k) {
        $v = Get-ItemProperty $k
        if ([string]$v.ProxyServer -match '(?:127\.0\.0\.1|localhost):(\d+)') { $port = [int]$Matches[1] }
        $cur = [string]$v.ProxyOverride
        $want = (@($BypassHosts) + @($cur -split ';' | Where-Object { $_ -and $BypassHosts -notcontains $_ })) -join ';'
        if ($want -ne $cur) { Set-ItemProperty $k -Name ProxyOverride -Value $want }
    }
    $ids = [int[]]@(Get-Process -Name $BrowserNames | ForEach-Object { $_.Id })
    if ($ids.Count -eq 0) { return 0 }
    return [CvgWd]::Reset($ids, $port, $false)
}
function Close-Claude {
    $files = Get-ClaudeFiles
    $p = @(Get-Process | Where-Object { $_.Path -and $files -contains $_.Path })
    if ($p.Count -gt 0) { $p | Stop-Process -Force }
    return $p.Count
}
if ($TestDir) { return }     # tests dot-source this file and call the functions themselves

Write-Log 'started'
$locked = $false; $sawAlive = $false; $ended = 0; $closed = 0
$last = Get-Date; $wakeGrace = [DateTime]::MinValue
while ($true) {
    Start-Sleep -Seconds 1
    $now = Get-Date
    # the PC slept (this loop did not run for a while): give the guard a moment to write again
    if (($now - $last).TotalSeconds -gt 8) { $wakeGrace = $now.AddSeconds(20) }
    $last = $now
    $age = if ([System.IO.File]::Exists($Heartbeat)) { ($now.ToUniversalTime() - [System.IO.File]::GetLastWriteTimeUtc($Heartbeat)).TotalSeconds } else { 1e9 }
    if ($age -lt $StaleSec) {
        if ($locked) { Write-Log "the guard is back (browser connections ended meanwhile: $ended, Claude programs closed: $closed)" }
        $locked = $false; $sawAlive = $true; $ended = 0; $closed = 0; continue
    }
    if ($now -lt $wakeGrace) { continue }
    if ($locked) {
        # still no guard: keep the browsers locked, and close Claude if it takes long
        try { $n = Lock-Browsers; if ($n -gt 0) { $ended += $n } } catch { }
        if ($age -ge $CloseSec) { try { $n = Close-Claude; if ($n -gt 0) { $closed += $n; Write-Log "the guard is still away -> closed $n Claude program(s)" } } catch { } }
        continue
    }
    try {
        try { $n = Lock-Browsers; if ($n -gt 0) { $ended += $n } } catch { }
        $n = Lock-Claude
        $locked = $true
        Write-Log "guard not answering (last heartbeat $([int][Math]::Min($age, 999999)) s ago) -> Claude locked on all adapters ($n program(s) + Claude servers + browsers)"
        # Only when the guard was running and then stopped (not at every Windows start, before anyone signs in)
        if ($sawAlive) { Write-Line $EventsFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  Claude مسدود شد — نگهبان جواب نداد؛ تا برگشتنش همه‌جا بسته‌ست" }
    } catch { Write-Log "lock error: $($_.Exception.Message)" }
}
