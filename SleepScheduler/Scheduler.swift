import Foundation
import AppKit

/// Figures out the next (sleep, wake) pair of Dates based on the user's per-day schedule,
/// then installs them with `pmset schedule`. Re-runs on launch, on wake, and schedule changes.
final class Scheduler {
    static let shared = Scheduler()
    private init() {}

    private let store = ScheduleStore.shared
    private var replanInFlight = false
    private var replanPending = false
    private var replanCompletions: [(ReplanOutcome) -> Void] = []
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

    private struct RecurringSchedule {
        let sleepWeekdays: String
        let wakeWeekdays: String
        let sleepMinutes: Int
        let wakeMinutes: Int

        var key: String {
            "repeat:\(sleepWeekdays)|\(wakeWeekdays)|\(sleepMinutes)|\(wakeMinutes)"
        }
    }

    enum ReplanOutcome {
        case skipped(String)
        case succeeded(String)
        case failed(String)
    }

    func replanIfNeeded(completion: ((ReplanOutcome) -> Void)? = nil) {
        if Thread.isMainThread {
            enqueueReplan(completion: completion)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.enqueueReplan(completion: completion)
            }
        }
    }

    private func enqueueReplan(completion: ((ReplanOutcome) -> Void)?) {
        if let completion {
            replanCompletions.append(completion)
        }
        guard !replanInFlight else {
            replanPending = true
            return
        }
        runReplan()
    }

    private func finishReplan(_ outcome: ReplanOutcome) {
        let completions = replanCompletions
        replanCompletions.removeAll()
        for completion in completions {
            completion(outcome)
        }
        replanInFlight = false
        if replanPending {
            replanPending = false
            runReplan()
        }
    }

    private func runReplan() {
        replanInFlight = true
        guard store.isEnabled else {
            // If user disabled scheduling, clear any pending events we installed.
            clearOurScheduledEvents { [weak self] ok, msg in
                guard let self else { return }
                self.lastInstalledKey = ""
                self.lastInstalledSleepAt = nil
                self.lastInstalledWakeAt  = nil
                if ok {
                    self.finishReplan(.succeeded("Scheduling paused and events cleared."))
                } else {
                    self.finishReplan(.failed("Pause requested, but clear failed: \(msg)"))
                }
            }
            lastInstalledKey = ""
            lastInstalledSleepAt = nil
            lastInstalledWakeAt  = nil
            return
        }
        backfillLastInstalledWindowIfNeeded()
        let now = Date()

        // Guard based on the configured schedule itself, not persisted install state.
        // This prevents any admin prompt during dark wakes even if UserDefaults state
        // is stale, missing, or from an older build.
        if let (sleepAt, wakeAt) = configuredSleepWindow(containing: now) {
            let msg = "Skipped replan — inside configured sleep window (\(Self.fmt(sleepAt)) → \(Self.fmt(wakeAt)))"
            EventLog.shared.log(.scheduled, detail: msg)
            finishReplan(.skipped(msg))
            return
        }

        // If we're currently inside an active sleep window (between the last installed
        // sleep and wake times), there's nothing to do — and more importantly, we must
        // NOT call osascript because the Mac is asleep / in a dark wake and nobody is
        // around to approve an admin-password prompt.
        if let sleepAt = lastInstalledSleepAt, let wakeAt = lastInstalledWakeAt,
           now >= sleepAt && now < wakeAt {
            let msg = "Skipped replan — inside sleep window (\(Self.fmt(sleepAt)) → \(Self.fmt(wakeAt)))"
            EventLog.shared.log(.scheduled, detail: msg)
            finishReplan(.skipped(msg))
            return
        }
        if let recurring = recurringScheduleIfPossible() {
            if recurring.key == lastInstalledKey {
                finishReplan(.skipped("Schedule already installed."))
                return
            }

            installRecurring(recurring) { [weak self] success, message in
                guard let self else { return }
                if success {
                    self.lastInstalledKey = recurring.key
                    self.lastInstalledSleepAt = nil
                    self.lastInstalledWakeAt  = nil
                    let msg = "Installed repeating schedule sleep \(recurring.sleepWeekdays) \(Self.clock(recurring.sleepMinutes)) → wake \(recurring.wakeWeekdays) \(Self.clock(recurring.wakeMinutes))"
                    self.store.appendLog(msg)
                    EventLog.shared.log(.scheduled, detail: msg)
                    self.finishReplan(.succeeded(msg))
                } else {
                    self.store.appendLog("Failed to install repeating schedule: \(message)")
                    EventLog.shared.log(.scheduled, detail: "FAILED repeat: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
                    self.finishReplan(.failed("Failed to install repeating schedule: \(message)"))
                }
            }
            return
        }

        guard let (sleepAt, wakeAt) = nextSleepAndWake(from: now) else {
            clearOurScheduledEvents { [weak self] ok, msg in
                guard let self else { return }
                self.lastInstalledKey = ""
                self.lastInstalledSleepAt = nil
                self.lastInstalledWakeAt  = nil
                if ok {
                    let log = "No upcoming sleep/wake — all days disabled. Cleared installed events."
                    self.store.appendLog(log)
                    self.finishReplan(.succeeded(log))
                } else {
                    let log = "No upcoming sleep/wake — all days disabled, but clear failed: \(msg)"
                    self.store.appendLog(log)
                    self.finishReplan(.failed(log))
                }
            }
            return
        }

        // Dedup: don't reinstall the same pair.
        let key = "\(Int(sleepAt.timeIntervalSince1970))_\(Int(wakeAt.timeIntervalSince1970))"
        if key == lastInstalledKey {
            lastInstalledSleepAt = sleepAt
            lastInstalledWakeAt  = wakeAt
            finishReplan(.skipped("Schedule already installed."))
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
                self.finishReplan(.succeeded(msg))
            } else {
                self.store.appendLog("Failed to schedule: \(message)")
                EventLog.shared.log(.scheduled, detail: "FAILED: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
                self.finishReplan(.failed("Failed to schedule: \(message)"))
            }
        }
    }

    private static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d:00", minutes / 60, minutes % 60)
    }

    private static func weekday(after weekday: Weekday) -> Weekday {
        Weekday(rawValue: weekday.rawValue == 7 ? 1 : weekday.rawValue + 1)!
    }

    private static func pmsetWeekdays(_ weekdays: [Weekday]) -> String {
        let unique = Set(weekdays)
        return [.mon, .tue, .wed, .thu, .fri, .sat, .sun]
            .filter { unique.contains($0) }
            .map { weekday in
                switch weekday {
                case .mon: return "M"
                case .tue: return "T"
                case .wed: return "W"
                case .thu: return "R"
                case .fri: return "F"
                case .sat: return "S"
                case .sun: return "U"
                }
            }
            .joined()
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

    /// Returns a recurring pmset schedule when all enabled days use the same sleep/wake
    /// times. This avoids nightly one-shot reinstalls and therefore avoids unattended
    /// admin-password prompts.
    private func recurringScheduleIfPossible() -> RecurringSchedule? {
        let enabled: [(Weekday, DaySchedule)] = Weekday.allCases.compactMap { weekday in
            let sched = store.schedule(for: weekday)
            return sched.enabled ? (weekday, sched) : nil
        }
        guard let first = enabled.first else { return nil }
        guard enabled.allSatisfy({
            $0.1.sleepMinutes == first.1.sleepMinutes &&
            $0.1.wakeMinutes == first.1.wakeMinutes
        }) else {
            return nil
        }

        let sleepDays = enabled.map(\.0)
        let wakeDays = enabled.map { weekday, sched in
            sched.wakeMinutes > sched.sleepMinutes ? weekday : Self.weekday(after: weekday)
        }

        return RecurringSchedule(
            sleepWeekdays: Self.pmsetWeekdays(sleepDays),
            wakeWeekdays: Self.pmsetWeekdays(wakeDays),
            sleepMinutes: first.1.sleepMinutes,
            wakeMinutes: first.1.wakeMinutes
        )
    }

    /// Returns the configured sleep window containing `now`, if any. This is independent
    /// of what was last installed in pmset, so it remains safe across app upgrades and
    /// stale UserDefaults.
    private func configuredSleepWindow(containing now: Date) -> (Date, Date)? {
        let cal = Calendar.current

        for offset in -1...0 {
            guard let candidateDay = cal.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekdayRaw = cal.component(.weekday, from: candidateDay)
            guard let weekday = Weekday(rawValue: weekdayRaw) else { continue }
            let sched = store.schedule(for: weekday)
            guard sched.enabled else { continue }
            guard let window = sleepWindow(startingOn: candidateDay, schedule: sched) else { continue }
            if now >= window.0 && now < window.1 { return window }
        }

        return nil
    }

    private func sleepWindow(startingOn day: Date, schedule sched: DaySchedule) -> (Date, Date)? {
        let cal = Calendar.current

        var sleepComps = cal.dateComponents([.year, .month, .day], from: day)
        sleepComps.hour = sched.sleepMinutes / 60
        sleepComps.minute = sched.sleepMinutes % 60
        sleepComps.second = 0
        guard let sleepDate = cal.date(from: sleepComps) else { return nil }

        let wakeDay: Date
        if sched.wakeMinutes > sched.sleepMinutes {
            wakeDay = day
        } else {
            guard let nextDay = cal.date(byAdding: .day, value: 1, to: day) else { return nil }
            wakeDay = nextDay
        }

        var wakeComps = cal.dateComponents([.year, .month, .day], from: wakeDay)
        wakeComps.hour = sched.wakeMinutes / 60
        wakeComps.minute = sched.wakeMinutes % 60
        wakeComps.second = 0
        guard let wakeDate = cal.date(from: wakeComps) else { return nil }

        return (sleepDate, wakeDate)
    }

    // MARK: - Planning

    /// Sleep immediately if we are inside a configured sleep window. This intentionally
    /// does not request admin privileges; `pmset sleepnow` is a direct user sleep request
    /// and acts as a stricter companion to the repeating pmset schedule.
    func forceSleepNowIfDue() {
        let now = Date()
        guard store.isEnabled,
              let (sleepAt, wakeAt) = configuredSleepWindow(containing: now) else {
            return
        }

        store.appendLog("Requesting immediate sleep for scheduled window \(Self.fmt(sleepAt)) → \(Self.fmt(wakeAt))")
        EventLog.shared.log(.scheduled, detail: "Requesting immediate sleep via pmset sleepnow for \(Self.fmt(sleepAt)) → \(Self.fmt(wakeAt))")
        runSleepNow { [weak self] success, message in
            if !success {
                self?.store.appendLog("Immediate sleep request failed: \(message)")
                EventLog.shared.log(.scheduled, detail: "FAILED sleepnow: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
    }

    func nextSleepTimeForForceTimer(from now: Date = Date()) -> Date? {
        nextSleepAndWake(from: now, minimumLeadTimeSeconds: 0)?.0
    }

    /// Given "now", find the next sleep time (today or later) and the matching wake time.
    /// Wake is on the same calendar day if wakeMinutes > sleepMinutes, otherwise the next day.
    func nextSleepAndWake(from now: Date, minimumLeadTimeSeconds: TimeInterval = Scheduler.minimumLeadTimeSeconds) -> (Date, Date)? {
        Self.nextSleepAndWake(
            from: now,
            days: store.days,
            minimumLeadTimeSeconds: minimumLeadTimeSeconds
        )
    }

    static func nextSleepAndWake(
        from now: Date,
        days: [Weekday: DaySchedule],
        minimumLeadTimeSeconds: TimeInterval = Scheduler.minimumLeadTimeSeconds,
        calendar: Calendar = .current
    ) -> (Date, Date)? {
        let cal = calendar
        // Look up to 8 days ahead to find an enabled day.
        for offset in 0..<8 {
            guard let candidateDay = cal.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekdayRaw = cal.component(.weekday, from: candidateDay)
            guard let weekday = Weekday(rawValue: weekdayRaw) else { continue }

            let sched = days[weekday] ?? .defaultSchedule()
            guard sched.enabled else { continue }

            // Build the sleep Date for this candidate day.
            var comps = cal.dateComponents([.year, .month, .day], from: candidateDay)
            comps.hour = sched.sleepMinutes / 60
            comps.minute = sched.sleepMinutes % 60
            comps.second = 0
            guard let sleepDate = cal.date(from: comps) else { continue }

            // Skip if sleep time has already passed (we need at least 2 min lead time).
            if sleepDate.timeIntervalSince(now) < minimumLeadTimeSeconds { continue }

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
        // Compose: clear prior schedules, then add new sleep + wakeorpoweron.
        // pmset's owner-filtered cancel syntax does not reliably remove duplicates,
        // so we clear scheduled events before installing the next pair.
        let owner = "SleepScheduler"
        let sleepStr = Self.df.string(from: sleepAt)
        let wakeStr  = Self.df.string(from: wakeAt)

        let script = """
        /usr/bin/pmset repeat cancel 2>/dev/null; \
        /usr/bin/pmset schedule cancelall 2>/dev/null; \
        /usr/bin/pmset schedule sleep "\(sleepStr)" "\(owner)" && \
        /usr/bin/pmset schedule wakeorpoweron "\(wakeStr)" "\(owner)"
        """
        runAsAdmin(shell: script, completion: completion)
    }

    private func installRecurring(_ recurring: RecurringSchedule, completion: @escaping (Bool, String) -> Void) {
        let script = """
        /usr/bin/pmset repeat cancel 2>/dev/null; \
        /usr/bin/pmset schedule cancelall 2>/dev/null; \
        /usr/bin/pmset repeat sleep \(recurring.sleepWeekdays) \(Self.clock(recurring.sleepMinutes)) wakeorpoweron \(recurring.wakeWeekdays) \(Self.clock(recurring.wakeMinutes))
        """
        runAsAdmin(shell: script, completion: completion)
    }

    private func clearOurScheduledEvents(completion: ((Bool, String) -> Void)? = nil) {
        let script = """
        /usr/bin/pmset repeat cancel 2>/dev/null; \
        /usr/bin/pmset schedule cancelall 2>/dev/null; \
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
            completion?(ok, msg)
        }
    }

    private func runSleepNow(completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.launchPath = "/usr/bin/pmset"
            task.arguments = ["sleepnow"]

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
