import SwiftUI

@main
struct SleepSchedulerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = ScheduleStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(store)
        } label: {
            // Moon icon in the menu bar. Changes to a filled moon when schedule is active.
            Image(systemName: store.isEnabled ? "moon.fill" : "moon")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var forceSleepTimer: Timer?
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide from Dock entirely — menu bar only.
        NSApp.setActivationPolicy(.accessory)

        EventLog.shared.log(.appLaunch, detail: "SleepScheduler started")

        // Observe sleep + wake so we can log the actual events and replan.
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(willSleep),
                       name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(didWake),
                       name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleDidChange),
                                               name: .sleepSchedulerScheduleDidChange, object: nil)

        // Plan on launch.
        Scheduler.shared.replanIfNeeded()
        scheduleForceSleepTimer()

        // Do not replan hourly. Timers can fire during macOS dark wakes while the
        // user is asleep, which can surface an unattended admin-password prompt.
        // We replan on launch, explicit UI changes, and real wake notifications.
    }

    @objc private func willSleep(_ note: Notification) {
        EventLog.shared.log(.sleep, detail: "System going to sleep")
    }

    @objc private func didWake(_ note: Notification) {
        EventLog.shared.log(.wake, detail: "System woke up")
        // After the Mac wakes up, install the next sleep/wake pair.
        Scheduler.shared.replanIfNeeded()
        scheduleForceSleepTimer()
    }

    @objc private func scheduleDidChange(_ note: Notification) {
        scheduleForceSleepTimer()
    }

    private func scheduleForceSleepTimer() {
        forceSleepTimer?.invalidate()
        forceSleepTimer = nil

        guard ScheduleStore.shared.isEnabled,
              let sleepAt = Scheduler.shared.nextSleepTimeForForceTimer() else {
            return
        }

        let delay = max(1, sleepAt.timeIntervalSinceNow)
        forceSleepTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Scheduler.shared.forceSleepNowIfDue()
            self?.scheduleForceSleepTimer()
        }
    }
}
