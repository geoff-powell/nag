# Nag for Windows

A standalone native Windows app built with C# and Windows Forms on .NET 10. No administrator access or third-party runtime packages are required. This is an initial Windows implementation, not full feature parity with the Apple apps.

## Run

Extract `Nag-win-x64.zip` and open `Nag.exe`. The portable download includes .NET. Keep the app in a stable folder before enabling **Settings → Enable open at login**. Code signing and an installer are not configured, so Windows SmartScreen may ask you to confirm the first run.

Create nags with a title, notes, start time, repeat, escalation and snooze allowance. Supported repeats: once, daily, weekdays and weekly. Completing repeating nags skips missed occurrences and retains the scheduled local time. Future repeating nags cannot be completed early. Reopen finished one-off nags from the Done filter.

Any nag can instead remind during a **time window**: chosen weekdays, from a start to an end time, every 5–240 minutes (for example every weekday, 9:30 AM–5:00 PM, every 30 minutes). The editor shows a live summary with the number of reminders a day. Nothing fires outside the window, the end minute is included, quiet hours still win, and escalation counts from the start of the current window. Marking it done ends that day's window; a window that passes undone nags again at the next one. A window ending before it starts runs past midnight and belongs to the day it starts on.

**Lists** holds simple task lists with tags (manage tags in Settings), progress, an Open section in list order and a Done section newest first. Tasks can be added, ticked off, reopened, moved up or down and deleted. A list can create or link one nag, and a nag links to at most one list. Its notification and the always-on-top panel show "X of Y done. Next: …", and the panel has **Done: <next task>** and **Open list** buttons (notification balloons can't carry actions). Windows nags have no separate "start" state, so ticking off a task starts the linked nag: it stays quiet for one base interval, then nags again. With **Stop when list is done** on, the nag stays quiet and doesn't count for locks while every task is done, and resumes when a task is added or reopened. Deleting a list keeps its nag; deleting a tag keeps its lists.

Closing the window keeps Nag in the notification area. Right-click its tray icon to open, add a nag or quit. A small always-on-top panel keeps due nags visible. Quiet hours suppress notifications and the panel, including across midnight; equal start/end hours disable the quiet interval, matching NagCore. Windows Do not disturb can silence notification balloons; Nag cannot bypass it. Nag must be running and the user logged in; it does not wake a sleeping PC.

App locks target selected `.exe` paths, either for a timer or while any nag is due. Snoozing does not clear an outstanding nag. Nag minimizes matching foreground apps without terminating them or discarding work, checking every two seconds. Emergency unlock suspends a lock for five minutes. You can disable locks or quit Nag. Windows system apps and Nag itself cannot be selected. Elevated apps that cannot be inspected, packaged apps without an accessible executable, websites and other Windows sessions are not covered. This is a voluntary focus aid, not a security boundary.

## Updates

Release builds check for a newer version about every six hours (first check a minute after Nag starts) and download it in the background. Nag then shows a notification and a **Restart to update** item in the tray menu and in **Settings → Updates**. If you don't restart, the update installs the next time Nag starts. Restarting during an active app lock asks first, because Nag stops enforcing the lock for a few seconds. Turn off **Check for updates automatically** in Settings to stop scheduled checks; **Check for updates** still works.

The feed is `windows-update.json` on the repository's `updates` release. Nag only accepts a zip hosted on this repository's releases, checks its size and SHA-256 against the manifest, unpacks it into `%LOCALAPPDATA%\Nag\updates`, and then replaces the files next to `Nag.exe`. The previous files are kept as `*.old` until the next start, and restored if the swap fails. The app folder must be writable, so keep Nag in a folder you own rather than Program Files. Builds without a build number (local builds, `--demo`, or `NAG_WINDOWS_HOME`) never update.

## Data and isolation

Windows owns a separate versioned JSON store at `%LOCALAPPDATA%\Nag\windows-state.json`. Lists, tags, a nag's list link and its time window are optional fields, so older stores load unchanged. Older Nag builds can read a newer store (a windowed nag looks like a daily nag at the window start), but saving from an older build drops lists, tags and windows. Writes use flushed temporary files and atomic replacement; the previous successful store is retained as `.bak`. Changed in-memory state is published only after saving successfully. A per-store mutex prevents ordinary duplicate instances. Do not share a custom directory between Windows accounts or edit it while Nag is running.

Invalid stores cause an error and exit without replacement. To recover, quit Nag, preserve the damaged file, inspect the backup and copy it to `windows-state.json`. There is no silent reset. Reminder text is personal data; protect it with your Windows account permissions.

Set `NAG_WINDOWS_HOME` to select a different directory. Login changes are disabled with this override. For a disposable demo with app enforcement and login changes disabled:

```powershell
$env:NAG_WINDOWS_HOME = Join-Path $env:TEMP ('nag-demo-' + [guid]::NewGuid())
.\Nag.exe --demo
```

Use a fresh demo directory; interactions persist there. `--background` starts normally in the tray.

iCloud sync, remote MCP, NFC/QR proof, step counts, custom/monthly/every-N-days repeats, strict termination and scheduled lock windows are not implemented. Windows never accesses the Swift shared store.

## Build and verify

Install the .NET 10 SDK on Windows and run from the repository root:

```powershell
dotnet build NagWindows/Nag.Windows -c Release
dotnet run --project NagWindows/Nag.Core.Tests -c Release
dotnet run --project NagWindows/Nag.Windows.Tests -c Release
# Optional foreground-app check on an interactive desktop:
dotnet run --project NagWindows/Nag.Windows.Tests -c Release -- --integration
./NagWindows/build.ps1
# Optional ARM64 build; verify on ARM64 hardware:
./NagWindows/build.ps1 -Runtime win-arm64
```

Artifacts: `build/Nag-win-x64/Nag.exe` and `build/Nag-win-x64.zip`. Packaging downloads .NET runtime packs if needed. Building does not install a service, login task, protocol handler or firewall rule. The Windows CI workflow runs checks and uploads the portable app.

`Nag.Core` owns scheduling, snoozing, quiet hours, lock activation and storage. `Nag.Windows` owns forms, the timer, tray and foreground app minimization. Dependency-free executable test projects cover core rules and actual form-control interactions with disposable stores. UI checks write control-rendered images to `build/windows-evidence`, logging actual dimensions when the runner constrains window size. These are not desktop screenshots.

Before distribution, check the packaged app on a normal Windows desktop at 100%, 150% and 200% scaling, wide and narrow windows, multiple monitors, keyboard navigation, notification delivery, tray restore/quit, suspend/resume, login behavior, and app minimization using a disposable app. Verify emergency unlock and timer expiry. Model tests and control rendering do not prove those OS integrations.

See [VERIFICATION.md](VERIFICATION.md) for actual local results and outstanding checks.
