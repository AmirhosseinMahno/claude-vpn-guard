# Changelog

## 1.4.0

- Allowed IPs window: "Change allowed IP…" is now "Allowed IPs…", a real list. Add or remove IPs row by row, then save once.
- Guards against mistakes: an empty list cannot be saved, internal addresses are refused, a current IP in Iran is not added, and removing the IP in use shows a warning first.
- Fix: while the list was being saved, its file was empty for a moment, and the guard could close Claude for no reason if it read the file right then. The file is now swapped in one go.
- The report says which IPs were added or removed, and says so when Claude was closed because its IP was removed from the list.
- The main page and guide are now in English; the full Persian guide is `README.fa.md`.

<div dir="rtl">

‏• **لیست IPهای مجاز:** گزینه‌ی «تغییر IP مجاز…» شد «لیست IPهای مجاز…». هر IP یه ردیف داره؛ از همون پنجره اضافه یا حذفش می‌کنی و آخرش یه بار ذخیره می‌زنی.

‏• **جلوی اشتباه رو می‌گیره:** لیست خالی ذخیره نمیشه، IP داخلی قبول نمیشه، IP فعلیت اگه مال ایران باشه اضافه نمیشه، و قبل از حذف IPای که باهاش وصلی هشدار میده.

‏• **رفع مشکل:** موقع ذخیره، فایل IPها یه لحظه خالی می‌شد و ممکن بود نگهبان همون لحظه Claude رو بی‌دلیل ببنده. حالا فایل یک‌جا عوض میشه.

‏• **گزارش دقیق‌تر:** می‌نویسه کدوم IP اضافه یا حذف شده، و اگه Claude به‌خاطر حذف IP بسته بشه همین رو میگه، نه «IP خود VPN عوض شد».

‏• **راهنما:** صفحه‌ی اصلی پروژه انگلیسی شد. راهنمای کامل فارسی توی فایل `README.fa.md` هست.

</div>

## 1.3.2

- Sleep: after every wake-up Claude is blocked until the exit IP is verified again. Sleep time is no longer counted in the reported numbers, and the report says how long the PC slept.
- The guard now starts blocked. Before, Claude was allowed for the first seconds until the first IP check. An update with the right IP does not close Claude (short-lived, admin-only handover note).
- Fix: a late "unlock" could switch the instant firewall lock off again just after a new block. Only the main thread now controls that lock, and an IP answer counts only for the network it was measured on.
- The exit-IP check has its own thread; firewall work and address lookups can no longer delay it. No fresh answer for about 20 s = blocked.
- Claude's programs are closed at the same time as the firewall lock, not after it.
- Watchdog: if the guard stops, browsers are cut off from Claude too, and after about 15 s the Claude programs are closed.
- New Claude versions get their firewall rule within seconds; rules of removed versions are cleaned up; new rules are added before old ones are removed. Added `downloads.claude.ai`, `pivot.claude.ai` and `*.mcp.claude.com`.
- The hourly address lookup asks all names at once and has a second DNS service as a backup.
- When the VPN was switched off, the report no longer says "the VPN's exit IP changed".

<div dir="rtl">

‏• **خواب لپ‌تاپ:** بعد از هر بار بیدار شدن، Claude مسدوده تا IP از نو تأیید بشه. زمان خواب دیگه توی عددهای گزارش حساب نمیشه (قبلاً چیزهایی مثل «۳۰۶۶۲۱۷ میلی‌ثانیه» می‌دیدی)، و گزارش میگه کامپیوتر چقدر خواب بوده.

‏• **نگهبان مسدود شروع می‌کنه:** قبلاً چند ثانیه‌ی اول روشن شدنش تا اولین چک IP، Claude آزاد بود. حالا تا IP تأیید نشه باز نمیشه. به‌روزرسانی با IP درست، Claude رو نمی‌بنده.

‏• **رفع مشکل:** اگه VPN درست بعد از آزاد شدن دوباره قطع می‌شد، قفل فوری چند ثانیه خاموش می‌موند. حالا قفل فقط دست یه بخشه، و جواب دیررسیده‌ی شبکه‌ی قبلی هم چیزی رو باز نمی‌کنه.

‏• **چک IP رشته‌ی جدا داره:** کارهای کند (فایروال، پیدا کردن آدرس‌ها) دیگه عقبش نمی‌ندازن. اگه خود چک حدود ۲۰ ثانیه جواب نده، Claude مسدود میشه.

‏• **بستن سریع‌تر:** برنامه‌های Claude هم‌زمان با قفل فایروال بسته میشن، نه بعد از اون.

‏• **نگهبانِ نگهبان قوی‌تر شد:** اگه نگهبان از کار بیفته، سایت Claude توی مرورگر هم قطع میشه و بعد از حدود ۱۵ ثانیه برنامه‌های Claude بسته میشن.

‏• **نسخه‌های جدید Claude:** فایل‌های تازه ظرف چند ثانیه قانون فایروال می‌گیرن و قانون نسخه‌های حذف‌شده پاک میشه. آدرس‌های `downloads.claude.ai`، `pivot.claude.ai` و `*.mcp.claude.com` هم اضافه شدن.

‏• **متن درست‌تر:** وقتی VPN خاموش شده، گزارش میگه «VPN قطع شد»، نه «IP خود VPN عوض شد».

</div>

## 1.3.1

- Fix: Chrome could keep claude.ai blocked ("This page is blocked") for up to 15 minutes after the right IP was back. The Chrome/Edge/Brave `URLBlocklist` policy is no longer used: Chrome reads registry policy only every 15 minutes, so it blocked late and unblocked late. The guard removes entries left by 1.3.0 (never the user's own). The instant browser cut-off (proxy bypass + ending browser connections) is unchanged.

<div dir="rtl">

‏• **رفع مشکل:** با اینکه IP درست بود، Chrome گاهی تا ۱۵ دقیقه claude.ai رو با پیام «This page is blocked» بسته نگه می‌داشت. دلیلش یه قفل اضافه روی Chrome، Edge و Brave بود که این مرورگرها فقط هر ۱۵ دقیقه یه بار می‌خوننش. این قفل حذف شد و نگهبان باقی‌مونده‌اش رو خودش پاک می‌کنه. قطع شدن فوری تب claude.ai مثل قبل کار می‌کنه، چون از راه تنظیمات پراکسی و قطع اتصال‌های مرورگر انجام میشه، نه از راه این قفل.

</div>

## 1.3.0

- Settings (allowed IPs, VPN adapters, learned Claude addresses) moved to the admin-only `config` folder. Changing the IP from the shield asks for UAC.
- New SYSTEM watchdog: blocks Claude on all adapters if the guard stops answering for 6 s (fail closed).
- After a guard start, Claude is not allowed until the exit IP has been verified once.
- Much lower CPU: event-driven network watch (route/interface/address notifications), firewall refresh on change or once a minute.
- Browser lock while Claude is blocked: Claude's sites are put on the system proxy bypass list (so they hit the firewall), browser connections to the local VPN proxy are reset (an open claude.ai tab is cut at once), and Chrome/Edge/Brave get a URLBlocklist policy. The firewall + browser part runs in the main thread within a fraction of a second, and a registry watcher puts the bypass back within milliseconds if the VPN app rewrites the proxy settings. All removed when the IP is verified again. The lockdown rule now also covers learned Claude addresses.
- Honest README section on what is and is not guaranteed.
- Event log: one line when a block starts and one summary line when it ends (duration and what happened meanwhile); in between only a new wrong server IP gets its own line.
- "Claude (VPN)" shortcut answers at once from the guard's status and says exactly why Claude was not opened.
- If Claude is opened while blocked and the guard closes it, a notification says why.
- `guard.ps1 -DryRun` also lists the programs that already have a firewall rule (programs.txt).

<div dir="rtl">

‏• **قفل تنظیمات:** ‏IP مجاز، کارت‌های VPN و آدرس‌های Claude به پوشه‌ی `config` رفتن که فقط ادمین می‌تونه عوضش کنه. تغییر IP از منوی سپر حالا یه بار اجازه‌ی ویندوز (UAC) می‌خواد، و هیچ برنامه‌ی دیگه‌ای نمی‌تونه یواشکی IP خودش رو مجاز کنه.

‏• **نگهبانِ نگهبان:** یه برنامه‌ی کوچیک با دسترسی SYSTEM. اگه نگهبان از کار بیفته، حداکثر بعد از ۶ ثانیه Claude رو روی همه‌ی کارت‌های شبکه می‌بنده، تا وقتی نگهبان برگرده و IP رو تأیید کنه.

‏• **بعد از روشن شدن نگهبان، تا IP یک بار تأیید نشده، Claude آزاد نمیشه** (حالت مهلت فقط بعد از اولین تأیید).

‏• **مصرف پردازنده خیلی کمتر:** به‌جای بررسی کامل در هر ۱۰۰ میلی‌ثانیه، خود ویندوز تغییر شبکه رو فوراً خبر میده. بررسی فایروال هم به‌جای هر ۵ ثانیه، فقط موقع تغییر یا هر یک دقیقه انجام میشه.

‏• **قفل مرورگر:** وقتی Claude مسدوده، سایت Claude توی Chrome، Edge و Brave هم باز نمیشه، و تب claude.aiای که از قبل باز بوده هم همون لحظه قطع میشه (سایت‌های Claude از مسیر پراکسی بیرون کشیده میشن و اتصال‌های باز مرورگر به پراکسی قطع میشن).

‏• **راهنمای صادق‌تر:** دقیقاً نوشته شده ابزار چی رو تضمین می‌کنه و چی رو نه.

‏• **گزارش کم‌حرف‌تر:** هر بار مسدود شدن یه خط موقع شروع داره و یه خط خلاصه موقع آزاد شدن (چقدر طول کشید و در این مدت چی شد). وسطش فقط سرور اشتباهِ تازه یه خط جدا می‌گیره.

‏• **میانبر «Claude (VPN)» فوری جواب میده:** وضعیت رو از خود نگهبان می‌خونه و اگه Claude باز نشه، دلیل دقیقش رو میگه.

‏• **اگه Claude موقع مسدودی باز بشه و نگهبان ببندتش،** یه پیام کنار ساعت میگه چرا.

‏• **‏`guard.ps1 -DryRun`** همه‌ی برنامه‌هایی که قانون فایروال دارن رو نشون میده، حتی وقتی بازشون نکردی.

‏• **ظاهر:** دکمه‌ی «ذخیره»ی IP علامت اجازه‌ی ویندوز رو داره، «روز بعد/قبل» وقتی روز دیگه‌ای نیست کم‌رنگ میشه، نوار پیشرفت نصب واقعاً پر میشه، عددها توی متن فارسی فارسی‌ان، و «بررسی کامل» نگهبانِ نگهبان و قفل تنظیمات رو هم نشون میده.

</div>

## 1.2.2
- Looks: the IP Save button shows the Windows permission shield, "Previous/Next day" are dimmed when there is no other day, the installer progress bar really fills, Persian text uses Persian digits for counts, and the full check also shows the backup watchdog and the settings lock. Texts no longer claim "every 0.1 s"; the installer intro says what is guaranteed.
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