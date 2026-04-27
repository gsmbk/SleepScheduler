import Foundation
import AppKit

/// Figures out the next (sleep, wake) pair of Dates based on the user's per-day schedule,
/// then installs them with `pmset schedule`. Re-runs on launch, on wake, and hourly.
final class Scheduler {
    static let shared = Scheduler()
    private init() {}

    private let store = ScheduleStore.shared
    // Persisted so relaunches don't reinstall (and re-prompt) an already-installed pair.
    private var lastInstalledKey: String {
        get { UserDefaults.standard.string(forKey: Keys.lastInstalledKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Keys.lastInstalledKey) }
    }

    private enum Keys {
        static let lastInstalledKey    = "SleepScheduler.lastInstalledKey"
        static let lastInstalledSleepAt = "SleepScheduler.lastInstalledSleepAt"
        static let lastInstalledWakeAt  = "SleepScheduler.lastInstalledWakeAt"
    }

    /// The sleep and wake times of the pair we last installed, persisted across relaunches.
    /// Used to detect when we're inside an active sleep window so we can skip replanning.
    private var lastInstalledSleepAt: Date? {
        get {
            let t = UserDefaults.standard.double(forKey: Keys.lastInstalledSleepAt)
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Keys.lastInstalledSleepAt) }
    }
    private var lastInstalledWakeAt: Date? {
        get {
            let t = UserDefaults.standard.double(forKey: Keys.lastInstalledWakeAt)
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Keys.lastInstalledWakeAt) }
    }

    private static let minimumLeadTimeSeconds: TimeInterval = 120

    func replanIfNeeded() {
        guard store.isEnabled else {
            // If user disabled scheduling, clear any pending events we installed.
            clearOurScheduledEvents()
            lastInstalledKey = ""
            lastInstalledSleepAt = nil
            lastInstalledWakeAt  = nil
            return
        }
        backfillLastInstalledWindowIfNeeded()

        // If we're currently inside an active sleep window (between the last installed
        // sleep and wake times), there's nothing to do — and more importantly, we must
        // NOT call osascript because the Mac is asleep / in a dark wake and nobody is
        // around to approve an admin-password prompt.
        let now = Date()
        if let sleepAt = lastInstalledSleepAt, let wakeAt = lastInstalledWakeAt,
           now >= sleepAt && now < wakeAt {
            EventLog.shared.log(.scheduled, detail: "Skipped replan — inside sleep window (\(Self.fmt(sleepAt)) → \(Self.fmt(wakeAt)))")
            return
        }

        guard let (sleepAt, wakeAt) = nextSleepAndWake(from: now) else {
            store.appendLog("No upcoming sleep/wake — all days disabled.")
            return
        }

        // Dedup: don't reinstall the same pair.
        let key = "\(Int(sleepAt.timeIntervalSince1970))_\(Int(wakeAt.timeIntervalSince1970))"
        if key == lastInstalledKey {
            lastInstalledSleepAt = sleepAt
            lastInstalledWakeAt  = wakeAt
            return
        }

        install(sleepAt: sleepAt, wakeAt: wakeAt) { [weak self] success, message in
            guard let self else { return }
            if success {
                self.lastInstalledKey    = key
                self.lastInstalledSleepAt = sleepAt
                self.lastInstalledWakeAt  = wakeAt
                let msg = "Scheduled sleep \(Self.fmt(sleepAt)) → wake \(Self.fmt(wakeAt))"
                self.store.appendLog(msg)
                EventLog.shared.log(.scheduled, detail: "sleep=\(Self.fmt(sleepAt))  wake=\(Self.fmt(wakeAt))")
            } else {
                self.store.appendLog("Failed to schedule: \(message)")
                EventLog.shared.log(.scheduled, detail: "FAILED: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
    }

    /// Newer builds persist the last installed sleep/wake dates separately from the
    /// dedupe key. If a user upgrades after a schedule was already installed, only the
    /// key exists. Recover the dates so the dark-wake guard works that same night.
    private func backfillLastInstalledWindowIfNeeded() {
        guard lastInstalledSleepAt == nil || lastInstalledWakeAt == nil else { return }

        let parts = lastInstalledKey.split(separator: "_")
        guard parts.count == 2,
              let sleepEpoch = TimeInterval(parts[0]),
              let wakeEpoch = TimeInterval(parts[1]) else { return }

        lastInstalledSleepAt = Date(timeIntervalSince1970: sleepEpoch)
        lastInstalledWakeAt  = Date(timeIntervalSince1970: wakeEpoch)
    }

    // MARK: - Planning

    /// Given "now", find the next sleep time (today or later) and the matching wake time.
    /// Wake is on the same calendar day if wakeMinutes > sleepMinutes, otherwise the next day.
    func nextSleepAndWake(from now: Date) -> (Date, Date)? {
        let cal = Calendar.current

        // Look up to 8 days ahead to find an enabled day.
        for offset in 0..<8 {
            guard let candidateDay = cal.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekdayRaw = cal.component(.weekday, from: candidateDay)
            guard let weekday = Weekday(rawValue: weekdayRaw) else { continue }

            let sched = store.schedule(for: weekday)
            guard sched.enabled else { continue }

            // Build the sleep Date for this candidate day.
            var comps = cal.dateComponents([.year, .month, .day], from: candidateDay)
            comps.hour = sched.sleepMinutes / 60
            comps.minute = sched.sleepMinutes % 60
            comps.second = 0
            guard let sleepDate = cal.date(from: comps) else { continue }

            // Skip if sleep time has already passed (we need at least 2 min lead time).
            if sleepDate.timeIntervalSince(now) < Self.minimumLeadTimeSeconds { continue }

            // Wake: same day if wakeMinutes > sleepMinutes, else next day.
            var wakeComps = cal.dateComponents([.year, .month, .day], from: candidateDay)
            if sched.wakeMinutes > sched.sleepMinutes {
                wakeComps.hour = sched.wakeMinutes / 60
                wakeComps.minute = sched.wakeMinutes % 60
                wakeComps.second = 0
                guard let wakeDate = cal.date(from: wakeComps) else { continue }
                return (sleepDate, wakeDate)
            } else {
                guard let nextDay = cal.date(byAdding: .day, value: 1, to: candidateDay) else { continue }
                var nextComps = cal.dateComponents([.year, .month, .day], from: nextDay)
                nextComps.hour = sched.wakeMinutes / 60
                nextComps.minute = sched.wakeMinutes % 60
                nextComps.second = 0
                guard let wakeDate = cal.date(from: nextComps) else { continue }
                return (sleepDate, wakeDate)
            }
        }
        return nil
    }

    // MARK: - pmset plumbing

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd/yy HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func fmt(_ d: Date) -> String { df.string(from: d) }

    private func install(sleepAt: Date, wakeAt: Date, completion: @escaping (Bool, String) -> Void) {
        // Compose: cancel our prior "SleepScheduler" events, then add new sleep + wakeorpoweron.
        // pmset `schedule cancelall` owner-filter requires the same owner string.
        // We use "SleepScheduler" as the owner so we only clear our own events.
        let owner = "SleepScheduler"
        let sleepStr = Self.df.string(from: sleepAt)
        let wakeStr  = Self.df.string(from: wakeAt)

        let script = """
        /usr/bin/pmset schedule cancelall sleep "\(owner)" 2>/dev/null; \
        /usr/bin/pmset schedule cancelall wakeorpoweron "\(owner)" 2>/dev/null; \
        /usr/bin/pmset schedule sleep "\(sleepStr)" "\(owner)" && \
        /usr/bin/pmset schedule wakeorpoweron "\(wakeStr)" "\(owner)"
        """
        runAsAdmin(shell: script, completion: completion)
    }

    private func clearOurScheduledEvents() {
        let owner = "SleepScheduler"
        let script = """
        /usr/bin/pmset schedule cancelall sleep "\(owner)" 2>/dev/null; \
        /usr/bin/pmset schedule cancelall wakeorpoweron "\(owner)" 2>/dev/null; \
        true
        """
        runAsAdmin(shell: script) { [weak self] ok, msg in
            if ok {
                self?.store.appendLog("Cleared scheduled events.")
                EventLog.shared.log(.cleared, detail: "Scheduled events cleared (app paused)")
            } else {
                self?.store.appendLog("Clear failed: \(msg)")
                EventLog.shared.log(.cleared, detail: "FAILED: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
    }

    /// Runs a shell command with admin privileges via osascript. The user will be
    /// prompted for their password the first time; the prompt is cached briefly by macOS.
    private func runAsAdmin(shell: String, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Escape double quotes and backslashes for AppleScript string literal.
            let escaped = shell
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let applescript = "do shell script \"\(escaped)\" with administrator privileges"

            let task = Process()
            task.launchPath = "/usr/bin/osascript"
            task.arguments = ["-e", applescript]

            let outPipe = Pipe()
            let errPipe = Pipe()
            task.standardOutput = outPipe
            task.standardError  = errPipe

            do {
                try task.run()
                task.waitUntilExit()
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: outData, encoding: .utf8) ?? ""
                let err = String(data: errData, encoding: .utf8) ?? ""

                DispatchQueue.main.async {
                    if task.terminationStatus == 0 {
                        completion(true, out)
                    } else {
                        completion(false, err.isEmpty ? "exit \(task.terminationStatus)" : err)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    completion(false, error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Test helpers

    /// Read current `pmset -g sched` output for display.
    func readCurrentSchedule(completion: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let task = Process()
            task.launchPath = "/usr/bin/pmset"
            task.arguments = ["-g", "sched"]
            let pipe = Pipe()
            task.standardOutput = pipe
            do {
                try task.run()
                task.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8) ?? ""
                DispatchQueue.main.async { completion(out) }
            } catch {
                DispatchQueue.main.async { completion("Error: \(error.localizedDescription)") }
            }
        }
    }
}
