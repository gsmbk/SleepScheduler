import Foundation
import Combine

/// Seven weekdays, indexed Sun...Sat to match Calendar.component(.weekday) which returns 1...7.
enum Weekday: Int, CaseIterable, Identifiable, Codable {
    case sun = 1, mon, tue, wed, thu, fri, sat
    var id: Int { rawValue }

    var shortName: String {
        switch self {
        case .sun: return "Sun"
        case .mon: return "Mon"
        case .tue: return "Tue"
        case .wed: return "Wed"
        case .thu: return "Thu"
        case .fri: return "Fri"
        case .sat: return "Sat"
        }
    }

    var fullName: String {
        switch self {
        case .sun: return "Sunday"
        case .mon: return "Monday"
        case .tue: return "Tuesday"
        case .wed: return "Wednesday"
        case .thu: return "Thursday"
        case .fri: return "Friday"
        case .sat: return "Saturday"
        }
    }
}

extension Notification.Name {
    static let sleepSchedulerScheduleDidChange = Notification.Name("SleepScheduler.scheduleDidChange")
}

/// A single day's schedule. If `enabled` is false, the Mac is not put to sleep on this day.
struct DaySchedule: Codable, Equatable {
    var enabled: Bool
    /// Sleep time in minutes since midnight (0...1439).
    var sleepMinutes: Int
    /// Wake time in minutes since midnight (0...1439). May be on the following calendar day
    /// (e.g. sleep 23:00 -> wake 05:00 = next day).
    var wakeMinutes: Int

    static func defaultSchedule() -> DaySchedule {
        // 23:00 sleep, 05:00 wake
        DaySchedule(enabled: true, sleepMinutes: 23 * 60, wakeMinutes: 5 * 60)
    }
}

final class ScheduleStore: ObservableObject {
    static let shared = ScheduleStore()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            Scheduler.shared.replanIfNeeded()
            NotificationCenter.default.post(name: .sleepSchedulerScheduleDidChange, object: nil)
        }
    }

    @Published var days: [Weekday: DaySchedule] {
        didSet {
            persistDays()
            scheduleDebouncedReplan()
            NotificationCenter.default.post(name: .sleepSchedulerScheduleDidChange, object: nil)
        }
    }

    // Debounce rapid picker changes so we don't fire osascript on every tick.
    private var replanWorkItem: DispatchWorkItem?
    private func scheduleDebouncedReplan() {
        replanWorkItem?.cancel()
        let item = DispatchWorkItem { Scheduler.shared.replanIfNeeded() }
        replanWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    @Published var lastActionLog: String = ""

    private enum Keys {
        static let enabled = "SleepScheduler.enabled"
        static let days = "SleepScheduler.days.v1"
    }

    private init() {
        self.isEnabled = UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? false

        if let data = UserDefaults.standard.data(forKey: Keys.days),
           let decoded = try? JSONDecoder().decode([String: DaySchedule].self, from: data) {
            var rebuilt: [Weekday: DaySchedule] = [:]
            for wd in Weekday.allCases {
                rebuilt[wd] = decoded[String(wd.rawValue)] ?? .defaultSchedule()
            }
            self.days = rebuilt
        } else {
            var seed: [Weekday: DaySchedule] = [:]
            for wd in Weekday.allCases { seed[wd] = .defaultSchedule() }
            self.days = seed
        }
    }

    private func persistDays() {
        var encodable: [String: DaySchedule] = [:]
        for (wd, sched) in days {
            encodable[String(wd.rawValue)] = sched
        }
        if let data = try? JSONEncoder().encode(encodable) {
            UserDefaults.standard.set(data, forKey: Keys.days)
        }
    }

    // MARK: - Helpers

    func schedule(for weekday: Weekday) -> DaySchedule {
        days[weekday] ?? .defaultSchedule()
    }

    func setSchedule(_ sched: DaySchedule, for weekday: Weekday) {
        days[weekday] = sched
    }

    func appendLog(_ line: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let entry = "[\(ts)] \(line)"
        DispatchQueue.main.async {
            // Keep last ~20 lines.
            var lines = self.lastActionLog.split(separator: "\n").map(String.init)
            lines.append(entry)
            if lines.count > 20 { lines = Array(lines.suffix(20)) }
            self.lastActionLog = lines.joined(separator: "\n")
        }
    }
}

extension Int {
    /// Format minutes-since-midnight as "HH:mm".
    var asClockString: String {
        let h = self / 60
        let m = self % 60
        return String(format: "%02d:%02d", h, m)
    }
}
