import Foundation

/// Stable JSON shape for `port --json`.
public struct ListenerReport: Encodable {
    let port: Int, pid: Int32, process, command: String
    let kind: String, label, project, folder, branch, note: String?
    let startedAt: Date, uptimeSeconds: Int, longRunning: Bool
    let startedBy: String, sessionClosed: Bool?
    let memoryBytes: UInt64?, cpuPercent: Double?
    let addresses: [String], reachableFromNetwork, portConflict, canStop: Bool
    let workerPids: [Int32]
    let container: Container?, brewService: String?

    public init(_ l: Listener) {
        port = l.port; pid = l.pid; process = l.process.name; command = l.process.command
        kind = l.kind.rawValue; label = l.label; project = l.project?.name; folder = l.project?.folder ?? l.folder
        branch = l.project?.branch; note = l.note
        startedAt = l.startDate; uptimeSeconds = max(0, Int(Date().timeIntervalSince(l.startDate))); longRunning = l.isLongRunning
        startedBy = l.origin.tool?.rawValue ?? "Unknown"; sessionClosed = l.origin.sessionClosed
        memoryBytes = l.memory; cpuPercent = l.cpuPercent.map { ($0 * 10).rounded() / 10 }
        addresses = l.addresses; reachableFromNetwork = l.networkReachable; portConflict = l.conflict; canStop = l.canStop
        workerPids = l.workers.map(\.pid); container = l.container; brewService = l.brewService
    }
}

public enum Format {
    public static func uptime(since d: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return "\(s / 86400)d \(s % 86400 / 3600)h"
    }
    public static func memory(_ b: UInt64?) -> String {
        guard let b else { return "–" }
        let mb = Double(b) / 1_048_576
        return mb < 1024 ? "\(Int(mb.rounded())) MB" : String(format: "%.1f GB", mb / 1024)
    }
    public static func cpu(_ c: Double?) -> String { c.map { String(format: "%.1f%%", $0) } ?? "–" }
    public static func start(_ d: Date) -> String {
        let day = Calendar.current.isDateInToday(d) ? "" : d.formatted(.dateTime.day().month(.abbreviated)) + " "
        return day + d.formatted(date: .omitted, time: .shortened)
    }
    public static func path(_ p: String) -> String {
        let h = NSHomeDirectory()
        return p == h ? "~" : p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }
    /// Names come from other programs. Removing control characters keeps them from changing the terminal or the layout.
    public static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map {
            [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0
        }))
    }
}
