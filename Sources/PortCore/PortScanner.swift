import Foundation

public enum ScanError: LocalizedError {
    case lsof(String)
    public var errorDescription: String? { if case .lsof(let m) = self { return "Could not read listening ports: \(m)" }; return nil }
}

/// All calls block, so use it off the main thread. Safe to share: internal state is locked.
public final class PortScanner: @unchecked Sendable {
    let lsofPath: String
    public let store: OriginStore
    let detector: ProjectDetector
    private let lock = NSLock()
    private var cpuSamples: [ProcessIdentity: (seconds: Double, at: Date)] = [:]
    private var knownOrigins: Set<ProcessIdentity> = []

    public init(store: OriginStore = OriginStore(), detector: ProjectDetector = ProjectDetector(), lsofPath: String = "/usr/sbin/lsof") {
        self.store = store; self.detector = detector; self.lsofPath = lsofPath
    }

    // MARK: lsof

    public func sockets(port: Int? = nil) throws -> [RawSocket] {
        let r: Exec.Result
        do { r = try Exec.run(lsofPath, ["-w", "-nP", port.map { "-iTCP:\($0)" } ?? "-iTCP", "-sTCP:LISTEN", "-Fpcutdn"]) }
        catch { throw ScanError.lsof(error.localizedDescription) }
        if r.timedOut { throw ScanError.lsof("lsof took too long") }
        // lsof exits with 1 when nothing matches, which is not an error.
        if r.status != 0, r.stdout.isEmpty, !r.stderr.isEmpty { throw ScanError.lsof(String(r.err.prefix(200))) }
        return LsofParser.parseListeners(r.out)
    }

    func folders(_ pids: [Int32]) -> [Int32: String] {
        guard !pids.isEmpty, let r = try? Exec.run(lsofPath, ["-w", "-a", "-p", pids.map(String.init).joined(separator: ","), "-d", "cwd", "-Fpn"]) else { return [:] }
        return LsofParser.parseFolders(r.out)
    }

    // MARK: scan

    /// - Parameter sampleCPU: wait briefly and measure CPU. Repeated scans don't need it, they compare with the previous one.
    public func scan(port: Int? = nil, sampleCPU: Bool = false) throws -> [Listener] {
        let raw = try sockets(port: port)
        var processes: [Int32: ProcessSummary] = [:]
        for pid in Set(raw.map(\.pid)) { processes[pid] = ProcessReader.summary(pid) } // nil: ended meanwhile
        let live = raw.filter { processes[$0.pid] != nil }
        let cwd = folders(Array(processes.keys))
        let uid = getuid()
        let stored = store.load()
        let ancestors = processes.mapValues { ProcessReader.ancestors(of: $0.pid) }

        if sampleCPU { _ = processes.values.map { cpu($0.identity) }; usleep(200_000) }
        let usage = processes.mapValues { cpu($0.identity) }
        var records: [OriginRecord] = []
        var rows: [Listener] = []
        for socks in Dictionary(grouping: live, by: { "\($0.pid)-\($0.port)" }).values {
            let p = processes[socks[0].pid]!, port = socks[0].port
            // A worker sharing its parent's socket is shown as part of the parent.
            let devices = Set(socks.map(\.device))
            func shares(_ other: ProcessSummary) -> Bool {
                live.contains { $0.pid == other.pid && $0.port == port && devices.contains($0.device) }
            }
            if ancestors[p.pid]!.contains(where: shares) { continue }
            let workers = processes.values.filter { o in
                o.pid != p.pid && ancestors[o.pid]!.contains { $0.pid == p.pid } && shares(o)
            }.sorted { $0.pid < $1.pid }

            let folder = cwd[p.pid]
            let project = folder.flatMap(detector.detect)
            let (kind, label) = Classifier.classify(port: port, process: p, myUID: uid, hasProject: project != nil)
            var origin = Origin.unknown
            if kind == .dev || kind == .database {
                let r = resolveOrigin(p, ancestors: ancestors[p.pid]!, stored: stored[p.identity])
                origin = r.origin
                if let rec = r.record { records.append(rec) }
            }
            let use = usage[p.pid]!
            rows.append(Listener(
                port: port, process: p, addresses: Array(Set(socks.map(display))).sorted(), kind: kind, label: label,
                project: kind == .dev ? project : nil, folder: folder, note: kind == .dev ? note(folder) : nil, origin: origin,
                memory: use.memory, cpuPercent: use.percent, workers: workers, conflict: false, container: nil,
                brewService: kind == .database ? Brew.service(for: p) : nil))
        }
        // Different processes on one port. Sharing one socket is normal for forked workers, so it doesn't count.
        for i in rows.indices {
            let mine = Set(live.filter { $0.pid == rows[i].pid && $0.port == rows[i].port }.map(\.device))
            rows[i].conflict = rows.contains { o in
                o.port == rows[i].port && o.pid != rows[i].pid
                    && mine.isDisjoint(with: live.filter { $0.pid == o.pid && $0.port == o.port }.map(\.device))
            }
        }
        if rows.contains(where: { $0.kind == .docker }) {
            let containers = Docker.containersByPort()
            for i in rows.indices where rows[i].kind == .docker { rows[i].container = containers[rows[i].port] }
        }
        store.merge(records)
        if port == nil { forgetEnded(Set(processes.values.map(\.identity))) }
        return rows.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Light background pass: one lsof call, then origin detection only for processes not seen before.
    public func trackOrigins() {
        guard let raw = try? sockets() else { return }
        let ids = Set(raw.map(\.pid)).compactMap(ProcessReader.identity)
        let fresh = lock.withLock { ids.filter { !knownOrigins.contains($0) } }
        guard !fresh.isEmpty else { return }
        let stored = store.load(), uid = getuid()
        var records: [OriginRecord] = []
        for id in fresh {
            guard let p = ProcessReader.summary(id.pid), p.identity == id else { continue }
            let port = raw.first { $0.pid == id.pid }!.port
            let kind = Classifier.classify(port: port, process: p, myUID: uid, hasProject: true).0
            if kind == .dev || kind == .database,
               let rec = resolveOrigin(p, ancestors: ProcessReader.ancestors(of: id.pid), stored: stored[id]).record { records.append(rec) }
        }
        store.merge(records)
        lock.withLock { knownOrigins = Set(ids) }
    }

    private func resolveOrigin(_ p: ProcessSummary, ancestors: [ProcessSummary], stored: OriginRecord?) -> (origin: Origin, record: OriginRecord?) {
        let markers = ProcessReader.argsAndMarkers(p.pid)?.markers ?? EnvMarkers()
        let d = OriginDetector.detect(ancestors: ancestors, markers: markers, serverStart: p.identity, lookup: ProcessReader.summary)
        return OriginStore.resolve(detected: d, stored: stored, process: p.identity, isAlive: ProcessReader.isAlive)
    }

    private func display(_ s: RawSocket) -> String { s.address == "*" ? (s.isIPv6 ? "::" : "0.0.0.0") : s.address }

    private func note(_ folder: String?) -> String? {
        guard let folder else { return "Folder can't be read" }
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: folder, isDirectory: &isDir) { return "Folder was deleted or can't be read" }
        return access(folder, R_OK | X_OK) == 0 ? nil : "Folder can't be read"
    }

    private func cpu(_ id: ProcessIdentity) -> (memory: UInt64?, percent: Double?) {
        guard let u = ProcessReader.usage(id.pid) else { return (nil, nil) }
        let now = Date()
        return lock.withLock {
            let old = cpuSamples.updateValue((u.cpuSeconds, now), forKey: id)
            guard let old, now.timeIntervalSince(old.at) > 0.05 else { return (u.memory, nil) }
            return (u.memory, max(0, (u.cpuSeconds - old.seconds) / now.timeIntervalSince(old.at) * 100))
        }
    }

    private func forgetEnded(_ live: Set<ProcessIdentity>) {
        lock.withLock { cpuSamples = cpuSamples.filter { live.contains($0.key) } }
    }
}
