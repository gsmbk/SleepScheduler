import Foundation
import AppKit

/// Append-only plain-text log of sleep and wake events, written as a fixed-width
/// table. Lives at ~/Library/Logs/SleepScheduler/events.log so Console.app and
/// the Finder treat it as a normal user log file.
final class EventLog {
    static let shared = EventLog()

    enum Event: String {
        case sleep      = "SLEEP"     // System went to sleep (observed)
        case wake       = "WAKE"      // System woke up (observed)
        case scheduled  = "SCHEDULED" // We installed a new pmset pair
        case cleared    = "CLEARED"   // We cleared pmset events (app paused)
        case appLaunch  = "LAUNCH"    // App started
    }

    let fileURL: URL

    private let queue = DispatchQueue(label: "SleepScheduler.EventLog", qos: .utility)
    private let iso: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {
        let fm = FileManager.default
        let logsDir = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("SleepScheduler", isDirectory: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.fileURL = logsDir.appendingPathComponent("events.log")
        ensureHeader()
    }

    // MARK: Writing

    /// Column layout: TIMESTAMP (19) | EVENT (9) | DETAIL (rest)
    private static let header =
        "TIMESTAMP            EVENT      DETAIL\n" +
        "-------------------  ---------  ------------------------------------------------------------\n"

    private func ensureHeader() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            try? Self.header.data(using: .utf8)?.write(to: fileURL)
        }
    }

    func log(_ event: Event, detail: String = "") {
        let ts = iso.string(from: Date())
        // Pad the event column to 9 chars so everything lines up.
        let evPadded = event.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
        let line = "\(ts)  \(evPadded)  \(detail)\n"
        queue.async { [fileURL] in
            if let data = line.data(using: .utf8) {
                if let handle = try? FileHandle(forWritingTo: fileURL) {
                    defer { try? handle.close() }
                    try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    // File got deleted — recreate with header, then append.
                    try? Self.header.data(using: .utf8)?.write(to: fileURL)
                    if let handle = try? FileHandle(forWritingTo: fileURL) {
                        defer { try? handle.close() }
                        try? handle.seekToEnd()
                        try? handle.write(contentsOf: data)
                    }
                }
            }
        }
    }

    // MARK: UI helpers

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    func openInDefaultEditor() {
        NSWorkspace.shared.open(fileURL)
    }

    /// Returns the last `lineCount` lines of the log for in-menu preview.
    func tail(_ lineCount: Int = 10) -> String {
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8) else {
            return "(log empty)"
        }
        // Strip the fixed header rows so the preview shows only event lines.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("TIMESTAMP") && !$0.hasPrefix("---") }
        let last = lines.suffix(lineCount)
        return last.joined(separator: "\n")
    }
}
