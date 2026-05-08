import SwiftUI
import AppKit

@main
struct SleepSchedulerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ScheduleStore.shared
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var forceSleepTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide from Dock entirely — menu bar only.
        NSApp.setActivationPolicy(.accessory)

        DispatchQueue.main.async { [weak self] in
            self?.configureStatusItem()
        }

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
        updateStatusItemIcon()
        scheduleForceSleepTimer()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover?.isShown == true {
            popover?.performClose(sender)
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 410, height: 620)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarContentView()
                .environmentObject(store)
        )
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func configureStatusItem() {
        guard statusItem == nil else { return }
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover(_:))
        statusItem.button?.toolTip = "Sleep Scheduler"
        statusItem.isVisible = true
        self.statusItem = statusItem
        updateStatusItemIcon()
    }

    private func updateStatusItemIcon() {
        let image = NSImage(
            systemSymbolName: store.isEnabled ? "moon.fill" : "moon",
            accessibilityDescription: "Sleep Scheduler"
        )
        image?.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.button?.title = ""
        statusItem?.button?.imagePosition = .imageOnly
        statusItem?.length = NSStatusItem.squareLength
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
