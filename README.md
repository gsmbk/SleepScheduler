# Sleep Scheduler

A minimal SwiftUI menu bar app for macOS that puts your Mac to sleep on a per-weekday schedule and wakes it back up, so your Mac mini isn't running hot during hours you don't need it.

## How it works

Under the hood it uses macOS's built-in `pmset` utility to schedule one-time
`sleep` and `wakeorpoweron` events. On launch, on system wake, and on explicit
schedule changes, the app looks at your per-day schedule, finds the next sleep
and matching wake time, and installs them. Because `pmset schedule` requires
root, the app uses AppleScript (`do shell script ... with administrator privileges`) so you're prompted for your admin password the first time each
session — macOS caches the credential briefly after that.

A key limitation of `pmset repeat` is that it only supports one pair of
recurring events, so per-day custom schedules wouldn't fit. Instead the app
always installs only the *next* pair as a one-shot, then rolls the schedule
forward every time the Mac wakes.

## Setup

1. Open `SleepScheduler.xcodeproj` in Xcode (15 or later, macOS 13+ deployment target).
2. In the target's Signing & Capabilities tab, set your Team to your personal Apple ID. Bundle ID is `com.geo.SleepScheduler` — change it if you prefer.
3. Press ⌘R to build and run.
4. The Dock icon is suppressed — look for the moon icon in the top-right menu bar.

## First run

- Click the moon in the menu bar. Set your preferred sleep/wake times per day, uncheck any day you want the Mac to stay awake all night.
- Flip the main toggle to **Active**.
- You'll get a system prompt asking for your admin password the first time it tries to schedule events. Approve it. Subsequent writes within the session won't prompt again.
- Check the collapsible "Current system schedule" section inside the menu — it runs `pmset -g sched` and shows what's actually installed.

## Event log

Every sleep, wake, scheduled install, and clear is appended to a plain-text table at:

```
~/Library/Logs/SleepScheduler/events.log
```

Format:

```
TIMESTAMP            EVENT      DETAIL
-------------------  ---------  ------------------------------------------------------------
2026-04-23 22:59:57  SCHEDULED  sleep=04/23/26 23:00:00  wake=04/24/26 05:00:00
2026-04-23 23:00:02  SLEEP      System going to sleep
2026-04-24 05:00:14  WAKE       System woke up
```

The menu has **Reveal** (opens Finder at the file) and **Open** (opens it in your default editor — Console.app, TextEdit, etc.) buttons, plus a scrollable preview of the last 8 entries. The file is append-only; delete it manually if you want a fresh start (the app will recreate it with a header on the next event).

## Files

- `SleepSchedulerApp.swift` — MenuBarExtra entry point, wake/sleep observers, and force-sleep timer setup.
- `MenuBarContentView.swift` — SwiftUI UI for the popover (toggle, 7-day editor, status, log viewer).
- `ScheduleStore.swift` — `ObservableObject` that persists the per-day config in `UserDefaults`.
- `Scheduler.swift` — figures out next sleep/wake and shells out to `pmset` via `osascript`.
- `EventLog.swift` — append-only plain-text log of sleep/wake/schedule events.

## Caveats

- **Global schedule cleanup.** This app intentionally runs `pmset schedule cancelall` and `pmset repeat cancel` before installing its own schedule. If you use other tools that install `pmset` events, they can be removed.
- **Mac mini sleep ≠ shutdown.** `pmset sleep` puts the machine into sleep mode; power draw drops dramatically (a few watts), and thermal load effectively goes to zero. If you want a full shutdown instead, change `sleep` to `shutdown` in `Scheduler.swift` — but then Perplexity Computer won't resume until the Mac is powered on again (and `wakeorpoweron` will handle that).
- **Perplexity Computer during sleep.** While the Mac sleeps, any work the agent is doing on the local machine pauses. Cloud connectors and scheduled cron jobs that run in the cloud will still execute.
- **Battery/AC.** `pmset schedule` works on AC power. A Mac mini is always on AC, so that's fine for your case.
- **Admin prompts.** If the password prompt is disruptive, the polished fix is a privileged helper registered with `SMJobBless` — out of scope for v1 but straightforward to add later.

## Removing the schedule

- Turn the main toggle off — the app calls `pmset schedule cancelall` for its own events.
- To verify: run `pmset -g sched` in Terminal.
- To nuke all scheduled events manually: `sudo pmset repeat cancel && sudo pmset schedule cancelall`.

