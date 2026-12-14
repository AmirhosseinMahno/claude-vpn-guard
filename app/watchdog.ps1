# Claude VPN Guard - watchdog. Runs as SYSTEM from Windows start (task "ClaudeVpnGuardWatchdog").
# The guard (guard.ps1) writes config\heartbeat every 2 s. If it stops doing that for 6 s (crashed, ended,
# the user logged off, or Windows just started), the watchdog blocks Claude on ALL network adapters with the
# firewall ("fail closed"). It never opens anything: the guard removes this lock itself once it is back and
# has checked the exit IP again. Uses almost no CPU (one file time check a second).
$ErrorActionPreference = 'SilentlyContinue'
$DataDir    = Join-Path $env:ProgramData 'ClaudeVpnGuard'
$ConfigDir  = Join-Path $DataDir 'config'           # admin-only (see Protect-ConfigDir in guard.ps1)
$Heartbeat  = Join-Path $ConfigDir 'heartbeat'
$Programs   = Join-Path $ConfigDir 'programs.txt'
$Learned    = Join-Path $ConfigDir 'learned-ips.txt'
$Flag       = Join-Path $ConfigDir 'watchdog-lock.flag'
$LogFile    = Join-Path $DataDir 'guard.log'
$EventsFile = Join-Path $DataDir 'events.log'
$Prefix     = 'ClaudeVpnGuard-Lockdown'   # same rules the guard uses while the exit IP is not verified
$ClaudeIPs  = @('160.79.104.0/21', '2607:6bc0::/48', '34.36.57.103', '34.120.108.227')
$Domains    = 'claude.ai', 'claude.com', 'anthropic.com', 'claudeusercontent.com', 'claudemcpcontent.com'
$PolicyKeys = 'HKLM:\SOFTWARE\Policies\Google\Chrome\URLBlocklist', 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\URLBlocklist', 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\URLBlocklist'
$StaleSec   = 6     # the guard writes every 2 s

function Write-Line($file, $line) { try { [System.IO.File]::AppendAllText($file, $line + "`r`n", [System.Text.Encoding]::UTF8) } catch { } }
function Write-Log($msg) { Write-Line $LogFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff')  [watchdog] $msg" }

function Lock-Claude {
    Get-NetFirewallRule -DisplayName "$Prefix*" | Remove-NetFirewallRule
    $i = 0
    $progs = @(Get-Content $Programs | ForEach-Object { $_.Trim() } | Where-Object { $_ -and (Test-Path $_) })
    foreach ($p in $progs) {
        $i++
        New-NetFirewallRule -DisplayName "$Prefix-$i" -Description 'Claude blocked: the guard is not answering (watchdog)' -Direction Outbound -Action Block -Program $p -Profile Any | Out-Null
    }
    $ips = @($ClaudeIPs) + @(Get-Content $Learned | ForEach-Object { $_.Trim() } | Where-Object { $t = $null; $_ -and [System.Net.IPAddress]::TryParse(($_ -split '/')[0], [ref]$t) })
    New-NetFirewallRule -DisplayName "$Prefix-IPs" -Description 'Claude websites blocked: the guard is not answering (watchdog)' -Direction Outbound -Action Block -RemoteAddress @($ips | Sort-Object -Unique) -Profile Any | Out-Null
    # browsers (Chrome / Edge / Brave) must not open Claude's sites either; the guard removes this when it is back
    foreach ($k in $PolicyKeys) {
        $cur = @(); if (Test-Path $k) { $it = Get-Item $k; $cur = @($it.GetValueNames() | Where-Object { $_ -match '^\d+$' } | Sort-Object { [int]$_ } | ForEach-Object { [string]$it.GetValue($_) }) }
        $want = @($cur | Where-Object { $Domains -notcontains $_ }) + $Domains
        if (($want -join '|') -eq ($cur -join '|')) { continue }
        if (-not (Test-Path $k)) { New-Item $k -Force | Out-Null }
        foreach ($n in (Get-Item $k).GetValueNames()) { if ($n -match '^\d+$') { Remove-ItemProperty $k -Name $n } }
        $i = 0; foreach ($v in $want) { $i++; New-ItemProperty $k -Name "$i" -Value $v -PropertyType String -Force | Out-Null }
    }
    try { [System.IO.File]::WriteAllText($Flag, (Get-Date).ToString('o')) } catch { }
    return $progs.Count
}

Write-Log 'started'
$locked = $false; $sawAlive = $false
$last = Get-Date; $wakeGrace = [DateTime]::MinValue
while ($true) {
    Start-Sleep -Seconds 1
    $now = Get-Date
    # the PC slept (this loop did not run for a while): give the guard a moment to write again
    if (($now - $last).TotalSeconds -gt 8) { $wakeGrace = $now.AddSeconds(20) }
    $last = $now
    $age = if ([System.IO.File]::Exists($Heartbeat)) { ($now.ToUniversalTime() - [System.IO.File]::GetLastWriteTimeUtc($Heartbeat)).TotalSeconds } else { 1e9 }
    if ($age -lt $StaleSec) { $locked = $false; $sawAlive = $true; continue }
    if ($now -lt $wakeGrace -or $locked) { continue }
    try {
        $n = Lock-Claude
        $locked = $true
        Write-Log "guard not answering (last heartbeat $([int][Math]::Min($age, 999999)) s ago) -> Claude locked on all adapters ($n program(s) + Claude servers)"
        # Only when the guard was running and then stopped (not at every Windows start, before anyone signs in)
        if ($sawAlive) { Write-Line $EventsFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  Claude مسدود شد — نگهبان جواب نداد؛ تا برگشتنش همه‌جا بسته‌ست" }
    } catch { Write-Log "lock error: $($_.Exception.Message)" }
}
