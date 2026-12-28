<p align="center"><img src="docs/images/banner-en.png" alt="Claude VPN Guard" width="100%"></p>

# 🛡️ Claude VPN Guard

<p align="center">
<a href="../../releases/latest"><img src="https://img.shields.io/badge/Download-latest%20release-22c55e?style=for-the-badge&logo=windows&logoColor=white" alt="Download"></a>
</p>

<p align="center">
<img src="https://img.shields.io/badge/version-1.4.0-2563eb" alt="version">
<img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6?logo=windows&logoColor=white" alt="Windows 10 | 11">
<img src="https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white" alt="PowerShell 5.1">
<img src="https://img.shields.io/badge/license-MIT-16a34a" alt="MIT">
<img src="https://img.shields.io/badge/telemetry-none-475569" alt="no telemetry">
<img src="https://img.shields.io/badge/language-English%20%2B%20Farsi-f59e0b" alt="English + Farsi">
</p>

<p align="center"><b>English</b> · <a href="README.fa.md">فارسی (Persian guide)</a></p>

A free, open-source Windows tool that makes sure **Claude** only works while you are connected through your **VPN** with **your own allowed IP address**.
If the VPN drops, the IP changes, or you connect to a different server, Claude is stopped: both the Claude app and claude.ai in your browser. If the VPN drops, the firewall blocks Claude from the very first moment. If the VPN app jumps to another server without dropping, the guard usually notices within about one second (the details are written honestly below).

> ⚠️ This is an **unofficial** tool. It is not made by, endorsed by, or connected to Anthropic (the company behind Claude).

### ⚡ Quick start (about 3 minutes)

1. Download `ClaudeVpnGuard-Windows.zip` from the **[latest release](../../releases/latest)**, right-click it and choose **Extract All**.
2. Connect your VPN to **your usual server**.
3. Double-click **`Install.bat`** and press **Install**. Done! 🎉

> New to this? Everything is explained step by step with screenshots below. Advanced user? Jump to [section 14](#advanced).

### ✨ Highlights

<div align="center">

| | Feature |
|:---:|:---:|
| 🧱 | **Always-on wall:** outside the VPN, Claude cannot send a single packet (Windows' own firewall) |
| ⚡ | **Reacts in a fraction of a second:** Windows reports every network change at once; the guard cuts Claude off the network first, then closes it |
| 🌐 | **Browsers too:** while Claude is blocked, claude.ai is cut off in Chrome, Edge and other browsers as well, even a tab that was already open |
| 🛟 | **A guard for the guard:** if the guard itself stops, Claude is blocked everywhere within 6 seconds |
| 🎯 | **Only your allowed IP:** the exit IP is checked with 4 separate services and with Claude's own servers |
| 🌍 | **The country Claude sees:** the real one, not the label on the VPN server |
| 🩺 | **One-click full check:** 11 protection layers with green ticks or red crosses |
| 📊 | **Daily and weekly report:** when and why Claude was closed, with colors and stats |
| 😌 | **No needless closing:** if the internet drops for a moment and comes back with the same IP, Claude stays open |
| 🔒 | **No data sent anywhere:** nothing about you leaves your computer |
| 🧹 | **Clean uninstall:** one click and Windows is exactly as before |

</div>

---

## Contents

1. [What exactly does it do?](#what)
2. [Requirements](#req)
3. [Installation, step by step](#install)
4. [After installing: the shield next to the clock](#tray)
5. [Opening Claude, and what it does to Chrome and other browsers](#open)
6. [The list of allowed IPs](#ip)
7. [The report window](#report)
8. [What happens when the internet or VPN drops?](#drop)
9. [Updating to a new version](#update)
10. [Uninstalling](#uninstall)
11. [FAQ and troubleshooting](#faq)
12. [Privacy: what does this tool send, and where?](#privacy)
13. [Limitations (honestly)](#limits)
14. [For advanced users](#advanced)
15. [License and disclaimer](#license)

---

<a id="what"></a>
## 1. What exactly does it do?

Say you only use Claude through one specific server (for example your VPN's Netherlands server), and you never want Claude to see your real IP or the IP of another server. This tool is a guard that is always watching:

<div align="center">

| Situation | What happens |
|:---:|:---:|
| VPN connected, IP is the allowed one | ✅ Claude is allowed and works normally |
| VPN disconnected | ⛔ Claude is closed immediately |
| Connected to another server (IP changed) | ⛔ Claude is closed and cannot open until you are back on the right server |
| Network changed (e.g. Wi-Fi → phone hotspot) | ⛔ Claude is closed until the IP is checked again |
| Internet dropped for a moment, came back with the same IP | ✅ Claude **stays open** (no pointless closing) |
| claude.ai in your browser | Whenever Claude is blocked, it is cut off at the same moment (section 5) |

</div>

**How does it work? (in plain words)**

1. **Firewall wall:** anything that tries to reach Claude's servers *without* the VPN (directly over Wi-Fi or cable) is always blocked by Windows' own firewall.
2. **Safe DNS:** Claude's web addresses are only looked up through the VPN, never through your normal internet provider.
3. **Always-awake guard:** Windows tells it about every network change at once. On any change the guard first cuts Claude off the internet, then closes Claude, then checks the IP again.
4. **IP check:** while Claude is open, the exit IP is checked every second (through the VPN itself). If it is not the allowed IP, Claude is closed.
5. **Browser:** while Claude is blocked, claude.ai in your browser stays cut off too (section 5).
6. **A guard for the guard:** a second small program watches the guard. If the guard stops, it blocks Claude everywhere (in the browser too) until the guard is back.
7. **Only Claude:** every other app and website keeps working normally.

---

<a id="req"></a>
## 2. Requirements

<div align="center">

| What | Notes |
|:---:|:---:|
| Windows 10 or 11 | 64-bit |
| Administrator rights | Only once, during installation |
| A VPN | Any VPN app works: Happ, v2rayN, Hiddify, WireGuard, OpenVPN, ... |
| A server with a fixed IP | Your server's exit IP must stay the same, because the tool works with that IP |
| Claude Desktop | If you don't have it: [claude.ai/download](https://claude.ai/download) |

</div>

Optional: install the [Vazirmatn](https://github.com/rastikerdar/vazirmatn/releases) font and the tool's menus and windows look nicer. It works fine without it.

> ℹ️ The installer, the tool's menus and windows, and this guide are all available in **English and Persian**. You pick the language in the install window and can switch at any time from the shield menu.

---

<a id="install"></a>
## 3. Installation, step by step

### Step 1: Download

From the **[Releases](../../releases)** page, download `ClaudeVpnGuard-Windows.zip`.

### Step 2: Extract (very important!)

**Right-click** the zip file → **Extract All...** → **Extract**.

> ❗ Do not run anything from inside the zip. Extract it first.
> A simple location like `Downloads` or `Desktop` is best.

### Step 3: Connect your VPN

Open your VPN app and connect to **the server** you want Claude to use. The installer will then detect the right IP by itself.

### Step 4: Run the installer

In the extracted folder, double-click **`Install.bat`**.

Windows may show two messages. Both are normal:

1. **Blue "Windows protected your PC" screen:** the file comes from the internet and has no paid digital signature, so Windows is careful. Click **More info** → **Run anyway**.
2. **"Do you want to allow this app to make changes...?":** this is the administrator permission. Click **Yes**.

### Step 5: The install window

The install window opens. If it is in Persian, press the **English** button at the top. The language you install in is also the language of the shield, its windows and its notifications (you can switch later from the shield menu).

<p align="center"><img src="docs/images/installer-1-ip-en.png" alt="Install window"></p>

1. Under **Current status** it should say **A connected VPN was found** and show your current IP.
2. The **Allowed IP for Claude** box should contain your server's IP. If not, press **Use current IP** or type it.
3. Click **Install**.

If no VPN is found, it looks like this. Connect the VPN and press **Check again**:

<p align="center"><img src="docs/images/installer-1-novpn-en.png" alt="No VPN found"></p>

### Step 6: Wait a few seconds

Each finished step gets a green tick:

<p align="center"><img src="docs/images/installer-2-progress-en.png" alt="Installing"></p>

### Step 7: Done! 🎉

<p align="center"><img src="docs/images/installer-3-done-en.png" alt="Installation finished"></p>

From now on:
- There is a **shield** next to the Windows clock.
- There is a **"Claude (VPN)"** icon on your desktop that opens Claude.
- There is a **"Claude VPN Guard"** icon (blue shield) on your desktop that opens the shield next to the clock and the report.
- The guard starts by itself every time Windows starts. You don't need to do anything.

---

<a id="tray"></a>
## 4. After installing: the shield next to the clock

Next to the Windows clock (bottom right) there is a small shield:

<div align="center">

| Shield | Meaning |
|:---:|:---:|
| ![green](docs/images/icon-ok.png) Green | Claude is allowed. VPN connected, IP correct |
| ![red](docs/images/icon-blocked.png) Red | Claude is blocked. VPN off or wrong IP |
| ![gray](docs/images/icon-off.png) Gray | The guard is not responding (see troubleshooting) |

</div>

Every time Claude is closed or allowed again, a small notification next to the clock says why (e.g. "VPN is not connected").

> Like other apps, the shield sits under the small **^** arrow next to the clock. To always see it, drag it next to the clock. If it stops for any reason, the guard starts it again within a minute or two. It stays closed only when you close it from its own menu.

**Click the shield** to open the menu:

<p align="center"><img src="docs/images/menu-dark-ok-en.png" alt="Shield menu"></p>

<div align="center">

| Menu item | What it does |
|:---:|:---:|
| Open Claude | Opens Claude if the IP is correct |
| Full check | Checks every protection layer right now and shows each one with a green tick or a red cross (see below) |
| Check IP again | Checks the IP and country right now; the menu stays open and shows the new result |
| Allowed IPs… | See, add or remove the allowed IPs (section 6) |
| Report | Opens the report window (section 7) |
| فارسی (Persian) | Switches the shield to Persian (the Persian menu has **English** here to switch back) |
| Close icon | Closes only the shield. **The guard keeps working** |

</div>

At the top of the menu, under the IP, you also see the **country** Claude sees you in (e.g. "Country: Netherlands"). It is asked from Claude's own servers and Cloudflare, so it is exactly what Claude sees, not the label your VPN app puts on the server.

### Full check

<p align="center"><img src="docs/images/fullcheck-good-dark-en.png" alt="Full check"></p>

One click and the guard checks everything through the VPN (takes a few seconds):

<div align="center">

| Row | What it checks |
|:---:|:---:|
| Guard | Running? |
| VPN | Connected? Through a proxy or a tunnel? |
| The VPN's own IP | Do 4 separate services all see the allowed IP? |
| The IP Claude's servers see | Do Claude's own servers see the same IP? |
| Country | Where does Claude see you? |
| Firewall wall | Does Claude really have no way out outside the VPN? |
| Backup watchdog | Running, ready to block Claude if the guard stops? |
| Settings lock | Can the allowed IP only be changed with Windows admin permission? |
| Safe DNS | Are Claude's names looked up through the VPN? |
| IPv6 | No leak through IPv6? |
| Claude | Allowed or blocked right now? |

</div>

Green = fine, orange = a note, red = a problem, grey = not checked. **Copy report** copies the result.

> 🔒 If the VPN's IP is wrong, Claude's servers are **deliberately not asked**, so even this check never shows a wrong IP to Claude.

To bring the shield back after closing it: double-click the **"Claude VPN Guard"** icon on your desktop (or Start menu → **Claude VPN Guard** folder). If the shield is already running, the same icon opens the report window.

---

<a id="open"></a>
## 5. Opening Claude

Best way: the **"Claude (VPN)"** icon on the desktop (or in the Start menu).

It asks the guard at once whether the VPN is connected and the IP is correct. If not, it does not open Claude and says exactly why (e.g. "The VPN is not connected" or "The VPN is on a server whose IP is not the allowed one").

> 💡 If you open Claude some other way (e.g. its normal icon), you are still protected: if the IP is not correct, the guard closes Claude at once and a notification next to the clock says why.

<a id="browser"></a>
### What does it do to Chrome and other browsers?

If you also use Claude on the **claude.ai** website:

<div align="center">

| Situation | What happens in the browser |
|:---:|:---:|
| VPN connected, IP correct | ✅ claude.ai works normally |
| VPN dropped, or the IP changed | ⛔ claude.ai is cut off at that moment, **even a tab that was already open** |
| Back on the right server | ✅ The lock is removed by itself. Just reload the page once (F5) |

</div>

A few simple notes:

1. **The tab is not closed, but it is cut off.** The page you already had stays on screen, but nothing leaves it any more. If you type a message and send it, it gets no answer or shows an error. That means the lock is working.
2. **Other websites work normally.** Only Claude's sites are cut off. Your browser and other tabs keep working.
3. **If you reload the page while Claude is blocked,** the browser says the site can't be reached. That is normal and means the lock is working.
4. **Which browsers?** Every browser that uses Windows' own proxy settings. Chrome, Edge, Brave, Opera, Vivaldi and Firefox all do by default.

> ⚠️ If you set a proxy **by hand** in the browser's own settings (pointing at the VPN app), the browser lock does not work in that browser. Keep the browser's proxy setting on its default ("use system settings").

---

<a id="ip"></a>
## 6. The list of allowed IPs

Click the shield → **Allowed IPs…**. Every IP has its own row:

<p align="center"><img src="docs/images/dialog-dark-en.png" alt="Allowed IPs window"></p>

- **Add:** type the IP and press **Add**. You can also type several at once, separated by commas.
- **Remove:** press the trash can on that row.
- **Save:** nothing changes until you press **Save**. Windows asks once whether to allow it. Press **Yes**. This is for safety: no other program can quietly change the allowed IPs.

### Your server changed and you got a new IP

1. Connect the VPN to the new server.
2. Open the list and press **Add current IP**. This button is only shown while your current IP is not in the list.
3. If you no longer use the old server, remove its IP.
4. Press **Save**. A few seconds later the shield turns green.

### Good to know

- Whenever your exit IP is **one of the IPs in the list**, Claude is allowed. You choose which server to connect to.
- If you remove the IP you are connected with, Claude is closed after you save. The window warns you first.
- The list cannot be empty. At least one IP is needed.
- Internal addresses (like `192.168.0.1`) are not accepted. Your current IP is not added if it is in Iran, so you cannot allow your own real IP by mistake.

---

<a id="report"></a>
## 7. The report window

Click the shield → **Report**, or double-click the shield:

<p align="center"><img src="docs/images/log-dark-en.png" alt="Report window"></p>

<div align="center">

| Part | Meaning |
|:---:|:---:|
| Last 7 days | One-week summary: which countries you connected from, how many different IPs, how many times the VPN's own IP changed, and how many times Claude was closed. More than one country here means the VPN sometimes connected to a server in another country (Claude was closed at that time) |
| Three numbers at the top | That day's stats: times Claude was closed · times the VPN's own IP changed (the VPN connected to another server; Claude was closed or blocked at that time) · times the internet dropped but Claude stayed open |
| Previous day / Next day | Move between days |
| The list | Everything that happened that day, newest on top |
| Copy | Copy that day's report |
| Save this day | Save that day's report as a text file |
| ? Help | Hover to see what the colors mean |

</div>

Each time Claude is blocked, the list shows **one line when it starts** and **one summary line when it ends** (how long it lasted and what happened meanwhile). If the VPN connects to a wrong server in between, that gets its own line too.

**Colors:**

<div align="center">

| Color | Meaning |
|:---:|:---:|
| 🟢 Green | Claude allowed, IP was correct |
| 🔴 Red | Claude closed (VPN dropped or wrong IP) |
| 🟠 Orange | Claude stays blocked (IP still not correct) |
| 🟡 Yellow | Internet or VPN dropped, but Claude stayed open |
| 🔵 Blue | Info: guard started, allowed IP changed, ... |

</div>

Reports are kept up to 2 MB (usually several months); older entries are removed automatically.

---

<a id="drop"></a>
## 8. What happens when the internet or VPN drops?

**If the internet drops for a moment** (e.g. your phone hotspot gets a call) **and comes back with the same IP:**
Claude **stays open**. While the internet is completely down, no data goes anywhere, so there is no risk. When it comes back, the guard checks the IP first: if it is correct, Claude continues; if it changed, Claude is closed at once.

**If you disconnect the VPN yourself, switch servers, or the network changes:**
Claude **is closed**. Why? When the VPN reconnects it may be on a different server, and the guard needs about one second to check the new IP. Closing Claude guarantees that not even in that one second is any data sent from a wrong IP.

> 💡 Nothing ever goes to Claude with your real IP, not even before Claude is closed: the firewall wall is always on and blocks anything that tries to reach Claude without the VPN.

<a id="sleep"></a>
### What happens when I close the lid and the laptop goes to sleep?

You do not have to close or turn off anything first. But **Claude is usually closed**, and that is on purpose:

1. When you close the lid, Windows usually drops the VPN connection just before it sleeps. The guard blocks and closes Claude at that moment.
2. During sleep no program runs, so nothing is sent.
3. When the laptop wakes up, the Wi-Fi, the VPN server or the IP may have changed. So even if everything looks the same as before, the guard first blocks, checks the IP again, and allows Claude only if it is right.
4. When the shield is green, open Claude again. Your chats are still there, but a task that was running stays unfinished, so let it finish before you close the lid.

In the report you will see lines like "Claude closed — the PC went to sleep" or "blocked for: 51 min (the PC was asleep for 50 min of it)". Both are normal.

### If the VPN's own IP changes, does Claude see the new IP?

**No.** This is the most important point of this tool, so read it carefully.

Claude only "sees" an IP when a request from that IP reaches Claude's servers. If no request is sent, Claude's servers have no idea what IP your VPN has right now.

It's like your phone number changing: until you call someone, they never see your new number.

When your VPN app connects to a different server, this happens:

1. First the VPN disconnects. The guard closes Claude at that moment (usually in less than half a second).
2. Then the VPN connects with the new IP. Claude is already closed.
3. The guard sees the new IP, and because it is not allowed, Claude cannot open. If Claude tries to start, it is closed before it can even reach the internet.
4. When you connect to the right server again, Claude is allowed.

So the VPN's own IP changed, but Claude never sent a request from that IP and never saw it.

> 💡 When the report says **"the VPN's exit IP changed"**, it means your VPN app connected to another server and the guard closed or blocked Claude because of it. **It does NOT mean Claude connected with that IP.**

> ℹ️ This tool does not choose which server your VPN connects to; that is up to your VPN app and provider. The tool makes sure Claude only talks through the allowed IP. If your VPN's IP changes often, ask your provider for a config whose exit IP is always the same.

### In the short moment before Claude is closed, can my real IP leak?

**No.** Your real IP is not protected by the moment of closing. It is protected by another wall that is **always on**, even while the VPN is connected:

- Claude Desktop and Claude Code are fully blocked on Wi-Fi, cable and every other normal network adapter. Anything they try to send without the VPN is dropped by Windows itself before it leaves the computer.
- All Anthropic server addresses are blocked outside the VPN for every program, including the browser.
- Claude's web addresses can only be looked up through the VPN.

So if the VPN drops, every attempt Claude makes to connect hits this wall from the very first millisecond. Closing Claude is an **extra** layer. Connections that were already open were built on the VPN itself and die with it; they cannot continue over Wi-Fi.

### What exactly does this tool guarantee, and what not?

Honestly:

- **Guaranteed:** while the VPN is down, Claude has no way out over Wi-Fi or cable (the firewall wall, from moment zero).
- **Guaranteed:** if the guard itself stops, a small watchdog (running as SYSTEM) blocks Claude on all adapters and in the browser after about 6 seconds, and closes the Claude programs if the guard is not back after about 15 seconds. Only the guard opens things again, after verifying the IP.
- **Guaranteed:** the guard never assumes that all is well. When it starts, or when the PC wakes up from sleep, Claude is blocked until the IP is verified. If the IP check itself hangs for about 20 seconds, Claude is blocked.
- **Browsers too:** while Claude is blocked, claude.ai is cut off within a fraction of a second in every browser that uses Windows' proxy settings (the default for Chrome, Edge, Brave and others), even a tab that was already open. Plain explanation in [section 5](#browser), technical details in [section 14](#advanced).
- **Almost instant, but not zero:** if the VPN app jumps to another server **without dropping** (same adapter, same proxy port), Windows sees no change. Only the IP check notices, which runs every 1 s while Claude is open (plus a check with Claude's own servers every 5 s). So in this one case Claude may talk to the new server for about a second. If that matters to you, turn off automatic server switching in your VPN app.
- **Outside this tool:** the IP is only one signal. Windows time zone and language, the country of the card and phone number on your Claude account, and what you write in chats also show where you are. This tool only controls the network path.

### What do yellow and orange mean in the report?

<div align="center">

| Color | Meaning | What happens to Claude |
|:---:|:---:|:---:|
| 🟡 Yellow | The internet or VPN **did not answer at all** for a few seconds, the network did not change, and it came back **with the same correct IP** | Stays open: while the internet is completely down no data goes anywhere. As soon as an answer comes back the IP is checked; if it changed, Claude is closed at that moment |
| 🟠 Orange | Claude is blocked: either the VPN's IP is not the allowed one, or the VPN is not answering and Claude was not open at the time | Not allowed to open; if you open it, it is closed at once. When the right IP is confirmed, a green line appears and Claude is allowed |
| 🔴 Red | Claude was closed because the VPN dropped, the network changed, or the VPN's IP changed | Closed until the right IP is confirmed again |

</div>

> 💡 Many yellow lines mean your internet or VPN server is unstable (e.g. a phone hotspot). It has nothing to do with your safety.

---

<a id="update"></a>
## 9. Updating to a new version

1. Download the new version from Releases and extract it.
2. Double-click `Install.bat`.
3. Click **Update**.

Your allowed IP and reports are kept.

---

<a id="uninstall"></a>
## 10. Uninstalling

Any one of these:

1. Start menu → **Claude VPN Guard** folder → **Uninstall Claude VPN Guard**
2. Windows Settings → **Apps** → **Installed apps** → **Claude VPN Guard** → **Uninstall**
3. Double-click **`Uninstall.bat`** (in the downloaded folder)

It asks if you are sure; click **Yes**. Everything is removed: the guard, the shield, the firewall rules, DNS rule, shortcuts, settings and reports. Windows is exactly as before.

---

<a id="faq"></a>
## 11. FAQ and troubleshooting

<details>
<summary><b>Claude does not open: "the VPN is not connected, or your IP is not the allowed one"</b></summary>

1. Make sure the VPN is connected to the right server.
2. Click the shield → **Check IP again**.
3. If your server got a new IP, save it with **Allowed IPs…**.

</details>

<details>
<summary><b>The shield is gray</b></summary>

The guard is not responding. Restart Windows once. If that doesn't help, run `Install.bat` again and click **Update**.

</details>

<details>
<summary><b>I can't see the shield next to the clock</b></summary>

Click the **^** arrow next to the clock. If it isn't there either, double-click the **"Claude VPN Guard"** icon on your desktop.

</details>

<details>
<summary><b>Claude keeps getting closed</b></summary>

Open the report window and look at the reason:
- **"the VPN's exit IP changed"**: your VPN app connected to another server, so Claude was closed or blocked. Pick the right server, or add that server's IP if it should be allowed too.
- **"the VPN dropped"** / **"the network or VPN server changed"**: your VPN or internet connection is unstable.

</details>

<details>
<summary><b>The installer says "No connected VPN was found", but my VPN is connected</b></summary>

Some VPNs use a network adapter name the tool doesn't recognise. You can type the IP manually and continue. After installing, if the shield stays red, find your VPN adapter's name (PowerShell: `Get-NetAdapter`) and write it on one line in `C:\ProgramData\ClaudeVpnGuard\config\tunnel-adapters.txt` (this folder is admin-only: open Notepad with "Run as administrator").

</details>

<details>
<summary><b>My antivirus is suspicious of the files</b></summary>

The tool closes programs and creates firewall rules, which makes some antivirus programs nervous. All the code is open and readable (the `app` folder). If you downloaded it from the project's own page, you can allow it.

</details>

<details>
<summary><b>Only claude.ai in the browser doesn't work</b></summary>

First look at the shield next to the clock. If it is red, Claude is blocked and the site is closed on purpose (section 5). Connect the VPN to the right server.

If the shield is green but the site won't load, reload the page once (F5). If that does not help, fully close the browser and open it again.

</details>

<details>
<summary><b>The claude.ai tab is still on screen after the VPN dropped. Did Claude see my IP?</b></summary>

No. That is just the page that was already loaded. From the moment Claude is blocked, nothing leaves that tab. If you send something, it gets no answer or shows an error. Once you are back on the right server, reload the page.

</details>

<details>
<summary><b>The IP is right, but Chrome says "This page is blocked" or "Managed by your organization"</b></summary>

That came from version 1.3.0. It also set an extra Chrome lock that Chrome only reads every 15 minutes, so claude.ai could stay blocked for up to 15 minutes after the IP was right again. Version 1.3.1 no longer uses it, and the guard removes it.

If you still see that page: type `chrome://policy` in Chrome's address bar and press **Reload policies**, or close Chrome completely once and open it again.
</details>

---

<a id="privacy"></a>
## 12. Privacy: what does this tool send, and where?

This tool **does not collect or send any of your data to anyone**. The only thing it does on the internet is ask these services "what is my IP?", through the VPN, to learn the exit IP:

`api.ipify.org` · `checkip.amazonaws.com` · `ipv4.icanhazip.com` · `v4.ident.me` · `claude.ai/cdn-cgi/trace` · `api.anthropic.com/cdn-cgi/trace` · `www.cloudflare.com/cdn-cgi/trace` · `1.1.1.1/cdn-cgi/trace`

The last two (Cloudflare) are used only to learn the IP's **country**. All settings and reports stay on your own computer, in `C:\ProgramData\ClaudeVpnGuard`.

---

<a id="limits"></a>
## 13. Limitations (honestly)

- **No tool is 100%.** This one is very strict, but if the VPN provider silently switches the server behind the same config, it can take up to about one second for the guard to notice and close Claude.
- **A fixed IP is required.** If your server's exit IP keeps changing, Claude will keep getting blocked.
- **Windows only.**
- **A browser tab is cut off, not closed.** The page you had stays on screen, but nothing leaves it.
- **A proxy set by hand in the browser.** If you set the browser's own proxy by hand to the VPN app, the browser lock does not work there (the default setting is fine).

---

<a id="advanced"></a>
## 14. For advanced users

**Locations:**

<div align="center">

| What | Where |
|:---:|:---:|
| Program files (only admins can change them) | `C:\Program Files\ClaudeVpnGuard` |
| Settings and reports | `C:\ProgramData\ClaudeVpnGuard` |
| Allowed IP(s) (admin-only) | `C:\ProgramData\ClaudeVpnGuard\config\allowed-exit-ips.txt` |
| Simple report | `C:\ProgramData\ClaudeVpnGuard\events.log` |
| Technical log (milliseconds) | `C:\ProgramData\ClaudeVpnGuard\guard.log` |
| IP and country history | `C:\ProgramData\ClaudeVpnGuard\ip-history.log` |
| Last full check result | `C:\ProgramData\ClaudeVpnGuard\fullcheck.json` |
| Scheduled tasks | `ClaudeVpnGuard` (the guard, elevated), `ClaudeVpnGuardWatchdog` (backup watchdog, SYSTEM), `ClaudeVpnGuardTray` (the shield) |

</div>

**Commands** (PowerShell):

```powershell
$g = "$env:ProgramFiles\ClaudeVpnGuard\guard.ps1"
& $g -Check                       # show the status once
& $g -DryRun                      # show the firewall rules it would create
# as Administrator:
& $g -SetIP "203.0.113.10"        # set the allowed IP(s), comma separated
& $g -AllowCurrentIP              # add the current exit IP to the allowed list
```

**Install without the window** (admin PowerShell, inside the `app` folder):

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1 -AllowedIP 203.0.113.10
```

### Architecture and technical details

```mermaid
flowchart LR
    C["Claude apps<br/>Claude.exe · claude.exe · cowork-svc"] -->|"Wi-Fi / Ethernet"| FW{{"Windows Firewall<br/>ClaudeVpnGuard-Block-*"}}
    FW -->|"always blocked"| X["Internet with your real IP"]
    C -->|"VPN tunnel or 127.0.0.1 proxy"| V["VPN app"] --> S["VPN server<br/>allowed exit IP"] --> A["Claude servers"]
    G["guard.ps1<br/>elevated task"] -.->|"on every change (Windows notifications)"| N["proxy + route watch"]
    G -.->|"every 1 s, through the VPN"| S
    G -.->|"wrong IP / any change"| K["kill Claude + Lockdown rule"]
```

<div align="center">

| Layer | Technical details |
|:---:|:---:|
| Always-on wall | Outbound Block rules for `Claude.exe`, `cowork-svc.exe` and `claude.exe` (Claude Code) on every adapter that is not a VPN, plus a block of Anthropic's ranges (`160.79.104.0/21`, `2607:6bc0::/48`) and the Claude-only DNS servers for **all programs** on those adapters. Always on, whether the guard runs or not. The files of a new Claude version are found within 5 s, and rules of removed versions are cleaned up. On an update the new rules are added first and the old ones removed after that |
| Lockdown | At the moment of blocking, a pre-created rule (`ClaudeVpnGuard-FastLock`) is switched on within milliseconds and blocks Claude's addresses on **all** adapters (even the VPN tunnel). Then Block rules for the Claude programs are added on all adapters. All stay on until the exit IP is verified again |
| Browser lock | A browser talks to the VPN app's proxy (`127.0.0.1`), not to Claude directly, so the firewall alone cannot tell a claude.ai tab apart. While Claude is blocked: 1) Claude's domains are added to the Windows proxy bypass list (`ProxyOverride`), so the browser sends them directly and they hit the firewall wall; a registry watcher puts them back within milliseconds if the VPN app rewrites the list. 2) Browsers' open connections to every local port of the VPN core (e.g. xray) are cut with `SetTcpEntry`, several times in the first 1.5 s. All of it is removed once the IP is verified, and your own settings are left as they were |
| Safe DNS | Windows NRPT rule: Claude's domains are resolved only through `9.9.9.9` / `149.112.112.112`, which are blocked outside the VPN, so your ISP's DNS never sees Claude's names |
| Network watch | Windows reports every route, adapter or address change at once (`NotifyRouteChange2`, `NotifyIpInterfaceChange`, `NotifyUnicastIpAddressChange`), and the system proxy is read from the registry every 100 ms. Only when something changed (and once a second to be safe) the full check runs: the proxy and the adapter the route to a Claude server uses (`GetBestInterface`). Any change = blocked at once + re-check |
| Watchdog | `watchdog.ps1` runs as SYSTEM from Windows start. If the guard does not write its heartbeat (`config\heartbeat`) for 6 s, it puts the Lockdown rules on all adapters, adds Claude's sites to the user's proxy bypass list and cuts the connections of browsers and Claude to the VPN app. After 15 s it also closes the Claude programs. Only the guard opens them again, after verifying the IP |
| Exit-IP check | Every 1 s while Claude runs or is blocked, every 10 s otherwise. An answer counts only for the network it was measured on, so a late answer from the previous network opens nothing. No fresh answer for 20 s = blocked. Two services at once, the other two if they don't answer. While Claude runs, a second opinion every 5 s from Claude's own `cdn-cgi/trace` |
| Sleep | Every 100 ms the guard looks at how long Windows has slept (`GetTickCount64` minus `QueryUnbiasedInterruptTime`). If that grew by more than 2 s, everything is blocked until the IP is verified again. Sleep time is not counted in the reported numbers |
| Shared names | `*.mcp.claude.com` is on Google's shared servers, and blocking that address would break other sites. So while Claude is blocked, the name itself is blocked with an NRPT rule |
| Grace mode | If nothing answers (not even Claude's servers) but the network did not change, nothing gets out: Claude stays open and the first answer decides (right IP = carry on, wrong IP = close at once) |
| Closing | All Claude processes are ended at the same time as the firewall lock, not after it. The time since the last good check and Claude's open connections are written to `guard.log` |
| Four threads | Main (100 ms watch, lock, closing), exit-IP check, firewall, and country / history / full check / new Claude addresses / shield watchdog. One being slow never slows the others |
| Full check | Claude's servers are asked only after all 4 services saw an allowed IP, so the check itself never shows Claude a wrong IP |
| Country | From `cdn-cgi/trace` (`loc` field): Claude's own answer first, otherwise Cloudflare's |

</div>

**Privileges and security:** the guard runs elevated, the shield runs as a normal user. Program files live in `Program Files` (admin-only). The settings that decide what is allowed (allowed IP, VPN adapters, Claude addresses) live in `ProgramData\ClaudeVpnGuard\config`, which only admins can change. That is why changing the IP from the shield asks Windows for permission (UAC) once: no other program can quietly allow its own IP. The rest of the folder (reports and the shield's flags) stays writable for the shield.

**Files in the `app` folder:**

<div align="center">

| File | Purpose |
|:---:|:---:|
| `guard.ps1` | The guard: firewall, DNS, IP checks, closing Claude |
| `watchdog.ps1` | Watchdog (SYSTEM): blocks Claude everywhere if the guard stops answering |
| `tray-icon.ps1` | Shield next to the clock, menu, report window, allowed IPs window |
| `launch-claude.ps1` | The "Claude (VPN)" icon: opens Claude only with the right IP |
| `installer.ps1` | The install window |
| `setup.ps1` | The actual install steps |
| `uninstall.ps1` | Complete removal |

</div>

---

<a id="license"></a>
## 15. License and disclaimer

Released under the **MIT** license (see [LICENSE](LICENSE)): free to use, change and share.

- This tool is **unofficial** and not connected to Anthropic. "Claude" is a trademark of Anthropic.
- Your use of Claude must follow [Anthropic's terms](https://www.anthropic.com/legal). Anthropic offers Claude only in [supported countries](https://www.anthropic.com/supported-countries). How you use it, and any consequences for your account, are your own responsibility.
- The tool is provided "as is", without any warranty.
