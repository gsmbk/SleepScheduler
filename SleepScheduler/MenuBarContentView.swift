import SwiftUI

struct MenuBarContentView: View {
    @EnvironmentObject var store: ScheduleStore
    @State private var currentPmsetOutput: String = ""
    @State private var nextPair: String = "—"
    @State private var logTail: String = ""
    @State private var isReplanning = false
    @State private var schedulerStatus: StatusBadge = .idle

    private struct StatusBadge {
        let title: String
        let detail: String?
        let tone: Color
        let timestamp: Date

        static var idle: StatusBadge {
            StatusBadge(title: "Idle", detail: nil, tone: .secondary, timestamp: Date())
        }
    }

    private static let nextPairFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "E HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            Divider()

            daysGrid

            Divider()

            statusSection

            Divider()

            logSection

            Divider()

            footer
        }
        .padding(14)
        .frame(width: 380)
        .onAppear { refreshNextPair(); refreshPmset(); refreshLogTail() }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Image(systemName: "moon.zzz.fill")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sleep Scheduler")
                    .font(.headline)
                Text(store.isEnabled ? "Active" : "Paused")
                    .font(.caption)
                    .foregroundStyle(store.isEnabled ? .green : .secondary)
            }
            Spacer()
            Toggle("", isOn: $store.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("Scheduler active")
                .accessibilityValue(store.isEnabled ? "On" : "Off")
                .accessibilityHint("Turns automatic sleep scheduling on or off")
        }
    }

    // MARK: Days grid

    private var daysGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Weekly schedule")
                .font(.subheadline).bold()

            ForEach(orderedWeekdays, id: \.self) { day in
                DayRow(weekday: day)
            }
        }
    }

    /// Monday-first ordering for display.
    private let orderedWeekdays: [Weekday] = [.mon, .tue, .wed, .thu, .fri, .sat, .sun]

    // MARK: Status

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Next event:")
                    .font(.caption).bold()
                Text(nextPair)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    refreshNextPair()
                    refreshPmset()
                    refreshLogTail()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")
                .accessibilityLabel("Refresh schedule status")
                .accessibilityHint("Refreshes next event, installed system schedule, and recent log preview")
            }
            Group {
                Text(schedulerStatus.title)
                    .font(.caption)
                    .foregroundStyle(schedulerStatus.tone)
                if let detail = schedulerStatus.detail {
                    Text("\(detail) • \(Self.statusTimeFormatter.string(from: schedulerStatus.timestamp))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text(Self.statusTimeFormatter.string(from: schedulerStatus.timestamp))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Scheduler status")
            if !store.lastActionLog.isEmpty {
                ScrollView {
                    Text(store.lastActionLog)
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 60)
            }
            if !currentPmsetOutput.isEmpty {
                DisclosureGroup("Current system schedule") {
                    Text(currentPmsetOutput)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
        }
    }

    private func refreshNextPair() {
        if let (s, w) = Scheduler.shared.nextSleepAndWake(from: Date()) {
            let f = Self.nextPairFormatter
            nextPair = "sleep \(f.string(from: s)) → wake \(f.string(from: w))"
        } else {
            nextPair = "—"
        }
    }

    private func refreshPmset() {
        Scheduler.shared.readCurrentSchedule { out in currentPmsetOutput = out }
    }

    private func refreshLogTail() {
        logTail = EventLog.shared.tail(8)
    }

    // MARK: Log section

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Event log")
                    .font(.subheadline).bold()
                Spacer()
                Button("Reveal") { EventLog.shared.revealInFinder() }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reveal event log in Finder")
                Button("Open") { EventLog.shared.openInDefaultEditor() }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Open full event log")
                Button {
                    refreshLogTail()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh log preview")
                .accessibilityLabel("Refresh event log preview")
            }
            ScrollView {
                Text(logTail.isEmpty ? "(no events yet)" : logTail)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 90)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button(isReplanning ? "Scheduling…" : "Apply now") {
                isReplanning = true
                schedulerStatus = StatusBadge(title: "Scheduling...", detail: nil, tone: .blue, timestamp: Date())
                Scheduler.shared.replanIfNeeded { outcome in
                    schedulerStatus = statusBadge(from: outcome)
                    refreshNextPair()
                    refreshPmset()
                    refreshLogTail()
                    isReplanning = false
                }
            }
            .disabled(!store.isEnabled || isReplanning)
            .accessibilityHint("Installs or refreshes the next sleep and wake schedule")
            Link("Built By Geo", destination: Self.projectURL)
                .font(.caption)
                .accessibilityHint("Opens the Sleep Scheduler GitHub repository")
            Spacer()
            Text(versionBuildText)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .accessibilityHint("Closes Sleep Scheduler")
        }
    }

    private static let projectURL = URL(string: "https://github.com/gsmbk/SleepScheduler")!

    private var versionBuildText: String {
        let info = Bundle.main.infoDictionary
        let buildDate = info?["SleepSchedulerBuildDate"] as? String ?? ""
        let displayDate = formattedBuildDate(from: buildDate)
        return "Built \(displayDate)"
    }

    private static let statusTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM d, yy HH:mm:ss"
        return f
    }()

    private func statusBadge(from outcome: Scheduler.ReplanOutcome) -> StatusBadge {
        switch outcome {
        case .skipped(let message):
            return StatusBadge(
                title: "No changes needed",
                detail: compact(message),
                tone: .secondary,
                timestamp: Date()
            )
        case .succeeded(let message):
            return StatusBadge(
                title: "Schedule updated",
                detail: compact(message),
                tone: .green,
                timestamp: Date()
            )
        case .failed(let message):
            return StatusBadge(
                title: "Update failed",
                detail: compact(message),
                tone: .red,
                timestamp: Date()
            )
        }
    }

    private func compact(_ message: String) -> String {
        let clean = message.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count <= 120 { return clean }
        return String(clean.prefix(117)) + "..."
    }

    private func formattedBuildDate(from raw: String) -> String {
        guard !raw.isEmpty, !raw.hasPrefix("$(") else {
            return "unknown build date"
        }
        guard let parsed = Self.buildDateInputFormatter.date(from: raw) else {
            return raw
        }
        let month = Self.buildDateOutputFormatter.string(from: parsed)
        let day = Calendar.current.component(.day, from: parsed)
        let year = Calendar.current.component(.year, from: parsed)
        return "\(month) \(day)\(Self.ordinalSuffix(for: day)), \(year)"
    }

    private static let buildDateInputFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return f
    }()

    private static let buildDateOutputFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM"
        return f
    }()

    private static func ordinalSuffix(for day: Int) -> String {
        let teens = day % 100
        if teens >= 11 && teens <= 13 { return "th" }
        switch day % 10 {
        case 1: return "st"
        case 2: return "nd"
        case 3: return "rd"
        default: return "th"
        }
    }
}

// MARK: - Day row

struct DayRow: View {
    @EnvironmentObject var store: ScheduleStore
    let weekday: Weekday

    var body: some View {
        let sched = store.schedule(for: weekday)
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { sched.enabled },
                set: { new in
                    var s = store.schedule(for: weekday)
                    s.enabled = new
                    store.setSchedule(s, for: weekday)
                }
            )) {
                Text(weekday.shortName)
                    .frame(width: 40, alignment: .leading)
                    .font(.system(.body, design: .rounded))
            }
            .toggleStyle(.checkbox)

            TimePicker(title: "Sleep", minutes: Binding(
                get: { store.schedule(for: weekday).sleepMinutes },
                set: { new in
                    var s = store.schedule(for: weekday)
                    s.sleepMinutes = new
                    store.setSchedule(s, for: weekday)
                }
            ))
            .disabled(!sched.enabled)

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)
                .font(.caption)

            TimePicker(title: "Wake", minutes: Binding(
                get: { store.schedule(for: weekday).wakeMinutes },
                set: { new in
                    var s = store.schedule(for: weekday)
                    s.wakeMinutes = new
                    store.setSchedule(s, for: weekday)
                }
            ))
            .disabled(!sched.enabled)
        }
        .opacity(sched.enabled ? 1.0 : 0.5)
    }
}

// MARK: - Time picker (hour + minute stepper backed by a Date)

struct TimePicker: View {
    let title: String
    @Binding var minutes: Int

    var body: some View {
        DatePicker(
            title,
            selection: Binding(
                get: { Self.dateFrom(minutes: minutes) },
                set: { new in minutes = Self.minutesFrom(date: new) }
            ),
            displayedComponents: [.hourAndMinute]
        )
        .labelsHidden()
        .datePickerStyle(.compact)
        .frame(width: 90)
    }

    private static func dateFrom(minutes: Int) -> Date {
        var c = DateComponents()
        c.hour = minutes / 60
        c.minute = minutes % 60
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func minutesFrom(date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
