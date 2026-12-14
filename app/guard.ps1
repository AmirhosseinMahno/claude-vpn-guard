# Claude VPN Guard (v2 - works with any VPN: Happ, v2rayN, WireGuard, OpenVPN, ...)
#
# Claude is allowed ONLY when the public (exit) IP is exactly one of the allowed IPs.
#  1) Firewall: Claude programs + Claude/Anthropic servers are blocked on every real network
#     adapter (Wi-Fi, Ethernet, ...). Only VPN tunnel adapters and local proxies can reach them.
#  2) Lockdown: while the exit IP is not verified, Claude is blocked on ALL adapters.
#  3) DNS: Claude domain names are only resolved through the VPN (never via your ISP's DNS).
#  4) Watchdog (every 100 ms): any network change (proxy on/off, route changes) blocks Claude
#     at once until the exit IP is verified again. Claude processes are killed while blocked.
#  5) Exit IP check: through the VPN only, 4 services asked at the same time.
#     Every 2 s while Claude runs, every 10 s otherwise, every 1 s while blocked,
#     and immediately after any network change or when Claude starts.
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
    [int]$IntervalMs = 100
)

# ---------- shared code (used by both threads) ----------
$Shared = @'
$RulePrefix      = 'ClaudeVpnGuard-Block'
$LockdownPrefix  = 'ClaudeVpnGuard-Lockdown'
$DataDir         = Split-Path $LogFile
$EventsFile      = Join-Path $DataDir 'events.log'
$AllowedExitFile = Join-Path $DataDir 'allowed-exit-ips.txt'
$LearnedFile     = Join-Path $DataDir 'learned-ips.txt'
$ExtraTunnelFile = Join-Path $DataDir 'tunnel-adapters.txt'

# Anthropic's own network + CDN addresses for site assets
$ClaudeIPs = @('160.79.104.0/21', '2607:6bc0::/48', '34.36.57.103', '34.120.108.227')
# DNS servers used ONLY for Claude names (through the VPN); blocked outside the VPN
$ClaudeDnsServers = @('9.9.9.9', '149.112.112.112')
$ClaudeDomains = 'claude.ai', 'claude.com', 'anthropic.com', 'claudeusercontent.com', 'claudemcpcontent.com'
$ClaudeNames = 'claude.ai','www.claude.ai','api.claude.ai','assets.claude.ai','claude.com','www.claude.com',
               'anthropic.com','www.anthropic.com','api.anthropic.com','a-api.anthropic.com','a-cdn.anthropic.com',
               'console.anthropic.com','docs.anthropic.com','statsig.anthropic.com','mcp-proxy.anthropic.com',
               'claudeusercontent.com','claudemcpcontent.com'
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
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CvgNative { [DllImport("iphlpapi.dll")] public static extern int GetBestInterface(uint dwDestAddr, out uint pdwBestIfIndex); }'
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

# ---------- allowed exit IPs ----------
function Get-AllowedExitIPs {
    if (Test-Path $AllowedExitFile) {
        return @(Get-Content $AllowedExitFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
    }
    return @()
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
function Get-Bodies($Urls, [int]$TimeoutMs = 5000) {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $h = New-Object System.Net.Http.HttpClientHandler
    $h.UseProxy = $true; $h.Proxy = [System.Net.WebRequest]::GetSystemWebProxy(); $h.UseCookies = $false
    $c = New-Object System.Net.Http.HttpClient($h)
    $c.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
    $c.DefaultRequestHeaders.Add('Cache-Control', 'no-cache, no-store')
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
function Get-ClaudeProcesses($names) {
    if (-not $names) { $names = @('claude') }
    $list = @()
    foreach ($n in $names) {
        foreach ($p in [System.Diagnostics.Process]::GetProcessesByName($n)) {
            $path = $null; try { $path = $p.MainModule.FileName } catch { }
            # fail closed: a process called "claude" whose file can't be read is treated as Claude
            if ((Test-AnthropicFile $path) -or (-not $path -and $n -eq 'claude')) { $list += $p }
        }
    }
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
        $exe = Join-Path $_.FullName 'app\Claude.exe'; if (Test-Path $exe) { [void]$p.Add($exe) }
    }
    $roots = @("$env:LOCALAPPDATA\Claude-Data") + @(Get-ChildItem "$env:LOCALAPPDATA\Packages" -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'LocalCache\Local\Claude-Data' })
    foreach ($r in $roots) {
        Get-ChildItem -Path "$r\*\claude-code\*\*\claude.exe" -ErrorAction SilentlyContinue | ForEach-Object { [void]$p.Add($_.FullName) }
    }
    # Other ways Claude can be installed (normal installer, Claude Code standalone)
    foreach ($r in "$env:LOCALAPPDATA\AnthropicClaude", "$env:LOCALAPPDATA\Programs\Claude", "$env:ProgramFiles\Claude", "$env:USERPROFILE\.local\bin", "$env:USERPROFILE\.claude\local") {
        if (Test-Path $r) { Get-ChildItem $r -Recurse -Filter '*.exe' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'claude*.exe' } | ForEach-Object { [void]$p.Add($_.FullName) } }
    }
    foreach ($x in @($extraPaths)) { if ($x) { [void]$p.Add($x) } }
    return @($p | Sort-Object)
}

# ---------- firewall / DNS ----------
function Get-AllClaudeIPs {
    $l = @($ClaudeIPs) + @($ClaudeDnsServers)
    if (Test-Path $LearnedFile) { $l += @(Get-Content $LearnedFile | Where-Object { $_.Trim() }) }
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
function Update-Firewall($extraPaths, [switch]$WhatIf) {
    $progs = Get-ClaudePrograms $extraPaths
    $ifs   = Get-NonVpnInterfaces
    $ips   = Get-AllClaudeIPs
    if ($WhatIf) { return @{ Programs = $progs; Interfaces = $ifs; IPs = $ips } }
    $sig = ($progs -join '|') + '#' + ($ifs -join '|') + '#' + ($ips -join '|')
    if ($sig -ne $script:FwSignature) {
        Get-NetFirewallRule -DisplayName "$RulePrefix*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
        if ($ifs.Count -gt 0) {
            $i = 0
            foreach ($prog in $progs) {
                $i++
                New-NetFirewallRule -DisplayName "$RulePrefix-$i" -Description 'Claude only through a VPN tunnel or local VPN proxy' `
                    -Direction Outbound -Action Block -Program $prog -InterfaceAlias $ifs -Profile Any | Out-Null
            }
            New-NetFirewallRule -DisplayName "$RulePrefix-AnthropicIPs" -Description 'Claude websites only through the VPN (all programs)' `
                -Direction Outbound -Action Block -RemoteAddress $ips -InterfaceAlias $ifs -Profile Any | Out-Null
        }
        $script:FwSignature = $sig
        Write-GuardLog "firewall updated: $($progs.Count) program(s); blocked on: $($ifs -join ', ')"
    }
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

# While the exit IP is not verified: block Claude programs + Claude servers on ALL adapters
function Set-Lockdown([bool]$on, $extraPaths) {
    Get-NetFirewallRule -DisplayName "$LockdownPrefix*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if ($on) {
        $i = 0
        foreach ($prog in (Get-ClaudePrograms $extraPaths)) {
            $i++
            New-NetFirewallRule -DisplayName "$LockdownPrefix-$i" -Description 'Claude blocked: exit IP not verified' -Direction Outbound -Action Block -Program $prog -Profile Any | Out-Null
        }
        New-NetFirewallRule -DisplayName "$LockdownPrefix-IPs" -Description 'Claude websites blocked: exit IP not verified' -Direction Outbound -Action Block -RemoteAddress $ClaudeIPs -Profile Any | Out-Null
    }
}

# Hourly: look up Claude's addresses (through the VPN only) and remember new ones
function Update-ClaudeIPs {
    $known = Get-AllClaudeIPs
    $found = New-Object System.Collections.Generic.HashSet[string]
    $ok = 0
    $h = New-Object System.Net.Http.HttpClientHandler
    $h.UseProxy = $true; $h.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
    $c = New-Object System.Net.Http.HttpClient($h); $c.Timeout = [TimeSpan]::FromSeconds(10)
    try {
        foreach ($n in $ClaudeNames) {
            foreach ($t in 'A', 'AAAA') {
                try {
                    $r = $c.GetStringAsync("https://dns.google/resolve?name=$n&type=$t").Result | ConvertFrom-Json
                    $ok++
                    foreach ($ans in @($r.Answer)) { if ($ans.type -eq 1 -or $ans.type -eq 28) { [void]$found.Add($ans.data) } }
                } catch { }
            }
        }
    } finally { $c.Dispose() }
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
    Write-GuardLog "Claude address check: $ok lookups OK, no new addresses"
    return $false
}
'@

# ---------- background thread: exit IP checks + slow housekeeping ----------
$Housekeeping = @'
param($sync, $LogFile, $IsAdmin, $SharedCode)
. ([scriptblock]::Create($SharedCode))
$global:CvgSync = $sync
$lastFw =[DateTime]::MinValue; $lastSnap = [DateTime]::MinValue; $lastExit = [DateTime]::MinValue; $lastScan = [DateTime]::MinValue
$nextAddrCheck = (Get-Date).AddSeconds(60)
$lockdownOn = $null
$round = 0
$lastTrace = [DateTime]::MinValue
$graceUntil = $null; $graceStart = $null

function Set-ExitState($ok, $why, $ip, $allowed) {
    $prevOk = $sync.ExitOk; $prevWhy = $sync.Why
    $sync.ExitIP = $ip; $sync.Why = $why; $sync.ExitOk = $ok
    if ($ok) {
        if (-not $prevOk -or $prevWhy -ne '') {
            Write-GuardLog "exit IP verified: $ip -> Claude allowed"
            Write-Event "Claude آزاد شد — IP درسته ($ip)"
        }
        return
    }
    if ($why -eq $prevWhy -and -not $prevOk) { return }   # nothing new
    # If Claude was allowed until now, the main thread writes the "blocked" event itself (with timing).
    # If it was already blocked (e.g. after a network change), say here why it stays blocked.
    $ev = -not $prevOk
    switch ($why) {
        'wrong'     { Write-GuardLog "WRONG exit IP: $ip (allowed: $($allowed -join ', ')) -> Claude blocked"
                      if ($ev) { Write-Event "Claude مسدود موند — IP خود VPN عوض شده: $ip (مجاز: $($allowed -join '، '))" } }
        'split'     { Write-GuardLog "Claude's servers see a DIFFERENT IP: $ip (allowed: $($allowed -join ', ')) -> Claude blocked"
                      if ($ev) { Write-Event "Claude مسدود موند — سرور Claude یه IP دیگه می‌بینه: $ip" } }
        'noanswer'  { Write-GuardLog 'exit IP could not be verified (no answer through the VPN) -> Claude blocked'
                      if ($ev) { Write-Event 'Claude مسدود موند — VPN جواب نمیده' } }
        'novpn'     { Write-GuardLog 'no VPN (no working proxy and no tunnel route) -> Claude blocked'
                      if ($ev -and $prevWhy -ne 'netchange') { Write-Event 'Claude مسدود موند — VPN وصل نیست' } }
        'noallowed' { Write-GuardLog 'no allowed exit IP set -> Claude blocked (run guard.ps1 -SetIP <ip>)'
                      if ($ev) { Write-Event 'Claude مسدود موند — IP مجاز تنظیم نشده' } }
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
        if ($allowed.Count -eq 0)      { Set-ExitState $false 'noallowed' $null $allowed }
        elseif (-not $sync.VpnPresent) { Set-ExitState $false 'novpn' $null $allowed }   # never ask outside the VPN
        else {
            # Ask 2 services at once (alternating pairs, so no service is asked too often);
            # if neither answers, ask the other 2 at once. Still nothing -> block (fail closed).
            $pair = $ExitPairs[$round % 2]; $other = $ExitPairs[($round + 1) % 2]; $round++
            if ($graceUntil) {
                # VPN is stuck: ask ALL sources at once with a short timeout, so the moment the VPN works
                # again the exit IP is known within about 1-2 s (and a wrong server is caught at once).
                $ip = Get-ExitIP (@($ExitEndpoints) + @($ClaudeTraceEndpoints)) 2000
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
                # a proxy/tunnel change is caught by the network watch in 0.1 s). This is usually a short
                # VPN hiccup or the internet itself is gone (e.g. phone hotspot paused during a call).
                # Claude's own servers are asked too, over exactly Claude's path: if even they do not
                # answer, nothing of Claude's gets out, so there is nothing to protect by closing it.
                # Keep Claude open and ask every ~1 s (all sources at once) for as long as it takes;
                # the first answer decides: right IP -> carry on, wrong IP -> close at once.
                if ($sync.ExitOk -and $sync.ClaudeRunning) {
                    if (-not $graceUntil) {
                        $graceUntil = [DateTime]::MaxValue; $graceStart = Get-Date; $sync.CheckNow = $true
                        Write-GuardLog 'no answer through the VPN, not even from Claude''s servers (network unchanged, Claude open) -> nothing gets out; Claude stays open, asking every ~1 s'
                    } else { $sync.CheckNow = $true }
                } else { $graceUntil = $null; Set-ExitState $false 'noanswer' $null $allowed }
            }
            elseif ($allowed -notcontains $ip) { $graceUntil = $null; Set-ExitState $false 'wrong' $ip $allowed }
            else {
                if ($graceUntil) {
                    $secs = [int]((Get-Date) - $graceStart).TotalSeconds; $graceUntil = $null
                    $dur = if ($secs -ge 60) { "$([int][Math]::Floor($secs / 60)) دقیقه و $($secs % 60) ثانیه" } else { "$secs ثانیه" }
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
                else { Set-ExitState $true '' $ip $allowed }
            }
        }
        if ($forced) { $sync.ForcedDone = (Get-Date).ToString('o') }   # tells the tray icon "checked again"
        $now = Get-Date
    }

    if ($IsAdmin) {
        # 2) lockdown rule follows the exit IP state
        $wantLock = -not $sync.ExitOk
        if ($wantLock -ne $lockdownOn) {
            try { Set-Lockdown $wantLock $sync.ExtraPaths; $lockdownOn = $wantLock; Write-GuardLog "lockdown firewall rule: $(if ($wantLock) { 'ON' } else { 'OFF' })" } catch { Write-GuardLog "lockdown error: $($_.Exception.Message)" }
        }
        # 3) firewall + DNS rules
        if (($now - $lastFw).TotalSeconds -ge 5) {
            try { Update-Firewall $sync.ExtraPaths } catch { Write-GuardLog "firewall error: $($_.Exception.Message)" }
            $lastFw = Get-Date
        }
    }

    # 4) find all Anthropic programs (other install types, Claude Code ...) every 60 s
    if (($now - $lastScan).TotalSeconds -ge 60) {
        try { $f = Find-AnthropicProcesses; $sync.ProcNames = $f.Names; $sync.ExtraPaths = @(@($sync.ExtraPaths) + $f.Paths | Where-Object { $_ } | Sort-Object -Unique) } catch { }
        $lastScan = Get-Date
    }

    # 5) remember Claude's connections while allowed (shown in the log when something drops)
    if ($sync.ExitOk -and $sync.ClaudeRunning -and ($now - $lastSnap).TotalSeconds -ge 3) {
        try { $sync.Snap = Get-ClaudeConnections (Get-ClaudeProcesses $sync.ProcNames); $sync.SnapTime = Get-Date -Format 'HH:mm:ss.fff' } catch { }
        $lastSnap = Get-Date
    }

    # 6) hourly: new Claude server addresses
    if ($IsAdmin -and $sync.ExitOk -and $now -ge $nextAddrCheck) {
        try { if (Update-ClaudeIPs) { $lastFw = [DateTime]::MinValue } } catch { Write-GuardLog "address check error: $($_.Exception.Message)" }
        $nextAddrCheck = (Get-Date).AddHours(1)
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
            elseif (@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'tray-icon\.ps1' }).Count -eq 0) {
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

# ---------- one-shot commands ----------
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
    foreach ($x in $list) { $t = $null; if (-not [System.Net.IPAddress]::TryParse($x, [ref]$t)) { "Not a valid IP: $x"; exit 1 } }
    Set-Content -Path $AllowedExitFile -Value $list
    Write-GuardLog "allowed exit IP(s) set by user: $($list -join ', ')"
    Write-Event "IP مجاز عوض شد: $($list -join '، ')"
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
    $w = Update-Firewall $f.Paths -WhatIf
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

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-GuardLog 'WARNING: not elevated - firewall rules cannot be changed' }

$st = Get-VpnState
$sync = [hashtable]::Synchronized(@{
    Run = $true; VpnPresent = $st.Present; NetGen = 0; CheckNow = $true
    ExitOk = $true; ExitIP = $null; Why = ''; ClaudeRunning = $false
    ProcNames = @('claude'); ExtraPaths = @(); Snap = @(); SnapTime = $null
    TraceSeen = ''; Country = ''; FullCheck = $false; TrayAsked = $false; ForcedDone = ''; RecheckCountry = $false
})
$bg = [powershell]::Create()
[void]$bg.AddScript($Housekeeping).AddArgument($sync).AddArgument($LogFile).AddArgument($isAdmin).AddArgument($Shared)
$bgHandle = $bg.BeginInvoke()
$bg2 = [powershell]::Create()
[void]$bg2.AddScript($Insight).AddArgument($sync).AddArgument($LogFile).AddArgument($isAdmin).AddArgument($Shared)
$bg2Handle = $bg2.BeginInvoke()
Write-GuardLog "guard v2 started (check every $IntervalMs ms, admin=$isAdmin, allowed exit IP: $((Get-AllowedExitIPs) -join ', '))"
Write-Event "نگهبان روشن شد — IP مجاز: $((Get-AllowedExitIPs) -join '، ')"

$self = $MyInvocation.MyCommand.Path
$selfTime = (Get-Item $self).LastWriteTimeUtc
$lastSelf = Get-Date
$lastKey = $st.Key
$lastOkAt = Get-Date
$wasAllowed = $true
$hadClaude = $false
$blockedAt = $null
# Status file for the tray icon (tray-icon.ps1), and a flag file the tray uses to ask "check now"
$StatusFile = Join-Path $DataDir 'status.json'
$CheckFlag  = Join-Path $DataDir 'check-now.flag'
$FullFlag   = Join-Path $DataDir 'full-check.flag'
$lastStatus = ''; $lastStatusAt = [DateTime]::MinValue

while ($true) {
    $st = Get-VpnState
    $sync.VpnPresent = $st.Present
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

    $allowedNow = $st.Present -and $sync.ExitOk
    $procs = @(Get-ClaudeProcesses $sync.ProcNames)
    $sync.ClaudeRunning = $procs.Count -gt 0

    if (-not $allowedNow) {
        if ($procs.Count -gt 0) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-GuardLog "Claude blocked -> killed $($procs.Count) process(es): $(($procs | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')"
        }
        if ($wasAllowed) {
            $blockedAt = Get-Date
            $gapMs = [int]($blockedAt - $lastOkAt).TotalMilliseconds
            $snap = @($sync.Snap)
            Write-GuardLog "BLOCKED (last OK check: $($lastOkAt.ToString('HH:mm:ss.fff')), so the change happened at most $gapMs ms before)"
            Write-GuardLog "  Claude connections at $($sync.SnapTime) (last snapshot while allowed): $($snap.Count)"
            $snap | ForEach-Object { Write-GuardLog "    $_" }
            $reason = if (-not $st.Present) { 'VPN قطع شد' }
                      elseif ($sync.Why -eq 'wrong') { "IP خود VPN عوض شد ($($sync.ExitIP))" }
                      elseif ($sync.Why -eq 'split') { "سرور Claude یه IP دیگه می‌بینه ($($sync.ExitIP))" }
                      elseif ($sync.Why -eq 'noanswer') { 'VPN جواب نمیده' }
                      elseif ($sync.Why -eq 'noallowed') { 'IP مجاز تنظیم نشده' }
                      else { 'شبکه یا سرور VPN عوض شد' }
            $killed = if ($procs.Count -gt 0) { "Claude بسته شد — {0} ($($procs.Count) برنامه، در $gapMs میلی‌ثانیه)" } else { 'Claude مسدود شد — {0}' }
            Write-Event ($killed -f $reason)
        }
    } else {
        $lastOkAt = Get-Date
        if (-not $wasAllowed) { Write-GuardLog 'Claude allowed again' }
        # Claude just started -> verify the exit IP right now
        if ($procs.Count -gt 0 -and -not $hadClaude) { $sync.CheckNow = $true }
        if (((Get-Date) - $lastSelf).TotalSeconds -ge 5) {
            $lastSelf = Get-Date
            if ((Get-Item $self).LastWriteTimeUtc -ne $selfTime) {
                Write-GuardLog 'guard.ps1 changed -> reloading'
                $sync.Run = $false
                Start-Process conhost.exe -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$self`""
                $mutex.ReleaseMutex(); exit 0
            }
        }
    }
    $hadClaude = $procs.Count -gt 0
    $wasAllowed = $allowedNow

    # status for the tray icon: on every change, and at least every 2 s (so the tray knows the guard is alive)
    $why = if ($allowedNow) { 'ok' } elseif (-not $st.Present) { 'novpn' } else { [string]$sync.Why }
    $cty = [string]$sync.Country
    $country = if ($sync.ExitIP -and $cty.StartsWith("$($sync.ExitIP)|")) { $cty.Substring($cty.IndexOf('|') + 1) } else { '' }
    $key = "$allowedNow|$why|$($sync.ExitIP)|$($sync.ClaudeRunning)|$country|$($sync.ForcedDone)"
    if ($key -ne $lastStatus -or ((Get-Date) - $lastStatusAt).TotalSeconds -ge 2) {
        $lastStatus = $key; $lastStatusAt = Get-Date
        $obj = [ordered]@{ allowed = [bool]$allowedNow; why = $why; exitIP = [string]$sync.ExitIP; country = $country; forcedDone = [string]$sync.ForcedDone
                           allowedIPs = @(Get-AllowedExitIPs); claudeRunning = [bool]$sync.ClaudeRunning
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
    }
    Start-Sleep -Milliseconds $IntervalMs
}
