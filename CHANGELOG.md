# Changelog

## 1.2.2

- No more false "The guard is not running!" pop-ups. The guard now swaps its status file in one step, and the shield shows "off" only when the guard has really been silent for 15 seconds (a single unlucky read, or waking up from sleep, no longer counts).
- No pop-up in the first seconds after Windows starts, while the guard is still starting.

## 1.2.1

- No more empty PowerShell window: when Windows Terminal is the default terminal (Windows 11), the guard and the shield showed a blank window, and closing it made the shield come back every 30 seconds. Everything now runs through `conhost.exe --headless` (no window at all), including the shortcuts and the install window's background steps.

## 1.2.0

- The shield, its windows, notifications, the full check, the report and the saved report are now fully in English or fully in Persian, never mixed. The language picked in the install window is kept, and the shield menu has an "English / فارسی" item to switch at any time.
- "Claude (VPN)" and the uninstaller now show their messages in that language only.
- Separate Persian and English banners; English screenshots in the English guide.
- Guides: tables and images are centered.

## 1.1.3

- Full check: Happ's "Mixed" mode (TUN tunnel + system proxy together) is now shown as such, instead of only "through the proxy".
- Shield tooltip: the status line is Persian only, so it no longer gets scrambled.
- The shield sits in the ^ menu next to the clock again, like other apps (1.1.1 had pinned it next to the clock).

## 1.1.2

- Windows notifications now show "Claude VPN Guard" with the shield icon at the top, instead of "Windows PowerShell".

## 1.1.1

- Fix: Persian notifications and the shield tooltip are now laid out right-to-left (lines starting with "Claude" or "VPN" were scrambled).
- "Check IP again" keeps the menu open: the IP and country lines show "…" and reload, then the item says "checked ✓" with the time.
- The shield stays visible next to the clock (re-pinned on every start and checked every minute).
- The shield comes back by itself if it stops by mistake; only closing it from its own menu keeps it closed (until you open it from the desktop icon).

## 1.1.0

- New: **Full check** (بررسی کامل) in the shield menu. Checks every protection layer at once: guard, VPN, the exit IP from 4 separate services, the IP Claude's own servers see, the country, firewall wall, safe DNS, IPv6 and Claude itself. Claude's servers are asked only when the IP is already confirmed as allowed. Copy-report button.
- New: the shield menu shows the **country** Claude sees you in (from Claude's own servers / Cloudflare).
- New: **last 7 days** summary in the report window: countries, number of IPs, VPN IP changes, times Claude was closed.
- The shield icon task restarts itself if Windows ends it by mistake.
- Fix: the report window no longer fails when the log is empty.

## 1.0.0 — first public release

- Claude only works with your allowed VPN exit IP (one or more IPs).
- Firewall wall + safe DNS: nothing reaches Claude outside the VPN.
- Guard checks the network every 0.1 s and the exit IP every second while Claude is open.
- Claude stays open during a short internet drop if the IP comes back the same.
- Shield next to the clock (green / red / gray), menu, change-IP window, report window with daily stats.
- Double-click installer (Persian / English) and uninstaller; listed in Windows "Installed apps".