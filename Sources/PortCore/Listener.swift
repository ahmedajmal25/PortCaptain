import Foundation

public enum Kind: String, Codable, Sendable {
    case dev, database, docker
    /// macOS or another user's process
    case system
    case airplay
    /// A Claude, Grok, editor or terminal session itself
    case session
    /// A normal app or helper that isn't a dev server
    case app

    public var isMine: Bool { self == .dev || self == .database || self == .docker }
}

public struct Container: Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var image: String
}

/// One row: a process listening on a port. IPv4 and IPv6 of the same process are merged.
public struct Listener: Identifiable, Hashable, Sendable {
    public var port: Int
    public var process: ProcessSummary
    public var addresses: [String]
    public var kind: Kind
    public var label: String?
    public var project: ProjectInfo?
    public var folder: String?
    public var note: String?
    public var origin: Origin
    public var memory: UInt64?
    public var cpuPercent: Double?
    /// Child processes that share this server's socket
    public var workers: [ProcessSummary]
    /// Another, unrelated process listens on the same port
    public var conflict: Bool
    public var container: Container?
    /// Set when Homebrew runs this as a background service
    public var brewService: String?

    public var id: String { "\(process.identity.pid)-\(process.identity.startSec)-\(process.identity.startUsec)-\(port)" }
    public var pid: Int32 { process.pid }
    public var startDate: Date { process.identity.startDate }
    public var networkReachable: Bool { addresses.contains(where: LsofParser.isNetworkReachable) }
    public var isLongRunning: Bool { kind == .dev && Date().timeIntervalSince(startDate) > 12 * 3600 }
    public var canStop: Bool { kind == .dev || kind == .database || (kind == .docker && container != nil) }
    public var shortTitle: String { container?.name ?? project?.name ?? label ?? process.name }
    /// Adds the folder name when the package name would mislead. Used wherever something is about to be stopped.
    public var title: String {
        guard container == nil, let f = project?.differingFolderName else { return shortTitle }
        return "\(shortTitle) (\(f))"
    }
    public var whyNotStoppable: String? {
        switch kind {
        case .dev, .database: return nil
        case .docker: return container == nil ? "This belongs to Docker, but the container wasn't found. PortPilot never stops Docker itself." : nil
        case .system: return "This is a macOS system process or belongs to another user."
        case .airplay: return Listener.airplayHelp
        case .session: return "This is a running \(label ?? "session"). PortPilot never stops sessions."
        case .app: return "This is an app, not a dev server. Quit it from the app itself."
        }
    }
    public static let airplayHelp = "macOS uses this port for AirPlay Receiver. To free it, open System Settings > General > AirDrop & Handoff and turn off AirPlay Receiver."
}

public struct ListenerGroup: Identifiable {
    public let id: String
    public let name: String
    public let root: String?
    public let branch: String?
    public let listeners: [Listener]

    /// Groups by project folder, so two copies of one project stay apart.
    public static func make(_ listeners: [Listener]) -> [ListenerGroup] {
        var order: [String] = [], map: [String: [Listener]] = [:]
        for l in listeners {
            let key = l.container == nil ? (l.project?.root ?? "row:" + l.id) : "row:" + l.id
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(l)
        }
        return order.map { key in
            let rows = map[key]!
            let p = key.hasPrefix("row:") ? nil : rows[0].project
            return ListenerGroup(id: key, name: p?.groupName ?? rows[0].title, root: p?.root, branch: p?.branch, listeners: rows)
        }
    }
}
