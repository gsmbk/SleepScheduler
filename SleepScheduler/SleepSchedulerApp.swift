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

        // Plan on launch.
        Scheduler.shared.replanIfNeeded()

        // Replan once an hour as a safety net.
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Scheduler.shared.replanIfNeeded()
        }
    }

    @objc private func willSleep(_ note: Notification) {
        EventLog.shared.log(.sleep, detail: "System going to sleep")
    }

    @objc private func didWake(_ note: Notification) {
        EventLog.shared.log(.wake, detail: "System woke up")
        // After the Mac wakes up, install the next sleep/wake pair.
        Scheduler.shared.replanIfNeeded()
    }
}
