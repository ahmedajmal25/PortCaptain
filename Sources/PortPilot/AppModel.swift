import AppKit
import PortCore
import ServiceManagement
import SwiftUI

/// The panel at the top of the window: one question or result at a time.
enum Card {
    case confirm(StopPlan)
    case confirmDatabase(StopPlan)
    case confirmGroup(title: String, name: String, plans: [StopPlan])
    case working(String)
    case force([StopPlan])
    case watcher(message: String, Watcher, port: Int)
    case success(String)
    case problem(String)
}

enum PortAnswer: Equatable { case free(Int), message(String) }

@MainActor final class AppModel: ObservableObject {
    @Published private(set) var rows: [Listener] = []
    @Published private(set) var loaded = false
    @Published private(set) var scanning = false
    @Published private(set) var error: String?
    @Published private(set) var updated: Date?
    @Published var card: Card?
    /// Choice in the Kill questions: also stop nodemon and similar
    @Published var includeWatchers = true
    @Published var search = "" { didSet { if search != oldValue { checkSearchedPort() } } }
    @Published private(set) var answer: PortAnswer?
    @Published var showAll = UserDefaults.standard.bool(forKey: "showAll") { didSet { UserDefaults.standard.set(showAll, forKey: "showAll") } }
    @Published var expanded: Set<String> = []
    @Published var freeStart = "3000"
    @Published var toast: (text: String, ok: Bool)?
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered

    private let scanner = PortScanner()
    private let stopper: Stopper
    private let scanQueue = DispatchQueue(label: "portpilot.scan", qos: .utility)
    private let workQueue = DispatchQueue(label: "portpilot.work", qos: .userInitiated, attributes: .concurrent)
    private var visible = false
    private var loop: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init() {
        stopper = Stopper(scanner: scanner)
        loginStatus = SMAppService.mainApp.status
        restartLoop()
    }

    /// Fixed data for screenshots, without any scanning.
    init(preview: [Listener], error: String? = nil) {
        stopper = Stopper(scanner: scanner)
        rows = preview; loaded = true; self.error = error; updated = Date()
    }

    // MARK: scanning

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v { loginStatus = SMAppService.mainApp.status }
        restartLoop()
    }

    /// Open: full scan every 3 seconds. Closed: only note who started new servers, every 10 seconds.
    private func restartLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.visible { await self.refresh() } else { await self.track() }
                try? await Task.sleep(for: .seconds(self.visible ? 3 : 10), tolerance: .seconds(self.visible ? 0.3 : 2))
            }
        }
    }

    private func background<T: Sendable>(_ q: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { c in q.async { c.resume(returning: Result { try work() }) } }
    }

    private func track() async { let s = scanner; _ = await background(scanQueue) { s.trackOrigins() } }

    func refresh() async {
        guard !scanning else { return }
        scanning = true
        let s = scanner
        let result = await background(scanQueue) { try s.scan() }
        scanning = false
        loaded = true
        switch result {
        case .success(let r): rows = r; error = nil; updated = Date()
        case .failure(let e): error = e.localizedDescription
        }
        checkSearchedPort()
    }

    // MARK: list

    var searchedPort: Int? { Int(search.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }

    var visibleRows: [Listener] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rows.filter { showAll || $0.kind.isMine } }
        return rows.filter { l in
            // An exact port always shows its owner, also when system processes are hidden.
            if l.port == searchedPort { return true }
            guard showAll || l.kind.isMine else { return false }
            if Int(q) != nil { return String(l.port).hasPrefix(q) }
            return [l.title, l.project?.name, l.project?.branch, l.folder, l.process.name, l.label]
                .contains { $0?.localizedCaseInsensitiveContains(q) == true }
        }
    }
    /// Just the folder name, or "parent/name" when two different folders share a name.
    func shortFolder(_ path: String) -> String {
        func last(_ p: String) -> String { (p as NSString).lastPathComponent }
        let all = rows.compactMap(\.project).flatMap { [$0.folder, $0.root] }
        guard all.contains(where: { $0 != path && last($0) == last(path) }) else { return last(path) }
        let parts = path.split(separator: "/")
        let others = Set(all.filter { $0 != path && last($0) == last(path) })
        for n in 2...max(2, parts.count) {
            let s = parts.suffix(n).joined(separator: "/")
            if !others.contains(where: { $0.split(separator: "/").suffix(n).joined(separator: "/") == s }) { return s }
        }
        return path
    }
    var summary: String {
        guard loaded else { return "Looking for servers" }
        let n = devServers.count
        // One process can listen on several ports; count its memory once.
        let memory = Dictionary(devServers.map { ($0.pid, $0.memory ?? 0) }, uniquingKeysWith: { a, _ in a }).values.reduce(0, +)
        return n == 0 ? "No dev servers" : "\(n) dev server\(n == 1 ? "" : "s") · \(Format.memory(memory))"
    }

    var groups: [ListenerGroup] { ListenerGroup.make(visibleRows) }

    private func checkSearchedPort() {
        guard let port = searchedPort, !rows.contains(where: { $0.port == port }) else { answer = nil; return }
        Task {
            guard case .success(let state) = await background(workQueue, { PortProbe.test(port) }), port == searchedPort,
                  !rows.contains(where: { $0.port == port }) else { return }
            switch state {
            case .free: answer = .free(port)
            case .inUse: answer = .message(Stopper.hiddenOwner(port))
            case .unknown(let why): answer = .message("No visible process uses \(port), but it could not be tested: \(why).")
            }
        }
    }

    // MARK: small actions

    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        show(toast: "Copied \(s)", ok: true)
    }
    private func show(toast t: String, ok: Bool = false) {
        toast = (t, ok)
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { toast = nil } }
    }
    func openBrowser(_ l: Listener) {
        let local = l.addresses.contains { ["0.0.0.0", "::", "::1"].contains($0) || $0.hasPrefix("127.") }
        let host = local ? "localhost" : l.addresses.first.map { $0.contains(":") ? "[\($0)]" : $0 } ?? "localhost"
        if let u = URL(string: "http://\(host):\(l.port)") { NSWorkspace.shared.open(u) }
    }
    func openFolder(_ l: Listener) {
        guard let f = l.project?.folder ?? l.folder, FileManager.default.fileExists(atPath: f) else { card = .problem("The folder no longer exists."); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: f, isDirectory: true))
    }
    func copyNextFree() {
        guard let start = Int(freeStart), (1...65535).contains(start) else { show(toast: "Not a valid port"); return }
        let s = scanner
        Task {
            switch await background(workQueue, { PortProbe.nextFree(from: start, occupied: Set(try s.sockets().map(\.port))) }) {
            case .success(let p?): copy(String(p))
            case .success(nil): show(toast: "No free port")
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }
    func setLaunchAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { card = .problem("Launch at login could not be changed: \(error.localizedDescription)") }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval {
            card = .problem("macOS needs your approval: System Settings > General > Login Items, then turn on PortPilot.")
        }
    }

    // MARK: stopping

    var busy: Bool { if case .working = card { return true }; return false }

    func askStop(_ l: Listener) {
        let s = stopper
        Task {
            switch await background(workQueue, { try s.plan(l) }) {
            case .success(let p): includeWatchers = true; card = .confirm(p)
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }

    func askStop(_ g: ListenerGroup) {
        // Also those a search currently hides.
        ask(rows.filter { $0.project?.root == g.root && $0.kind == .dev }, name: g.name) { "Stop all \($0) servers of \(g.name)?" }
    }

    /// Only dev servers. Databases, containers, apps and system processes are never part of this.
    var devServers: [Listener] { rows.filter { $0.kind == .dev } }

    func askKillAll(_ servers: [Listener]? = nil) {
        ask(servers ?? devServers, name: "all dev servers") { $0 == 1 ? "Kill the only dev server?" : "Kill all \($0) dev servers?" }
    }

    private func ask(_ all: [Listener], name: String, title: @escaping (Int) -> String) {
        let s = stopper
        // One entry per process.
        var seen: Set<Int32> = []
        let targets = all.filter { seen.insert($0.pid).inserted }
        Task {
            switch await background(workQueue, { try targets.map { try s.plan($0) } }) {
            case .success(let p): includeWatchers = true; card = .confirmGroup(title: title(p.count), name: name, plans: p)
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }

    enum Method { case term, withWatcher, force, brew, container }

    func stop(_ plan: StopPlan, _ method: Method) {
        let l = plan.listener, s = stopper
        card = .working(method == .force ? "Force killing \(l.title)…" : "Stopping \(l.title)…")
        Task {
            let r = await background(workQueue) { () -> StopOutcome in
                switch method {
                case .term: return try s.stop(plan)
                case .withWatcher: return try s.stopWithWatcher(plan)
                case .force: return try s.stop(plan, force: true)
                case .brew: return try s.stopBrewService(plan)
                case .container: return try s.stopContainer(plan)
                }
            }
            await refresh()
            switch r {
            case .failure(let e): card = .problem(e.localizedDescription)
            case .success(.stillRunning):
                card = method == .force ? .problem("\(l.title) could not be killed. Port \(l.port) is still in use.") : .force([plan])
            case .success(.othersRemain(let o)): card = .problem("Stopped \(l.title), but port \(l.port) is still used by \(describe(o)).")
            case .success(.portFreeProcessAlive): card = .success("Port \(l.port) is free. PID \(l.pid) is still finishing its work.")
            case .success(.retaken(let t)): show(t, port: l.port)
            case .success(.stopped(let idle)):
                if method == .withWatcher, let w = plan.watcher {
                    card = .success("Stopped \(l.title) and \(w.name). Port \(l.port) is free.")
                } else if let w = idle, plan.watcher != nil {
                    // The question already offered to stop it and the answer was no, so don't ask again.
                    card = .success("Stopped \(l.title). Port \(l.port) is free. \(w.name) (PID \(w.process.pid)) is still running and may start it again.")
                } else if let w = idle {
                    card = .watcher(message: "\(l.title) is stopped and port \(l.port) is free. But \(w.name) (PID \(w.process.pid)) is still running and may start it again.", w, port: l.port)
                } else {
                    card = .success("Stopped \(l.title). Port \(l.port) is free.")
                }
                await watch([plan])
            }
        }
    }

    func stopAll(_ plans: [StopPlan], name: String, force: Bool = false) {
        let watchers = includeWatchers && !force
        let s = stopper, q = workQueue
        card = .working("Stopping \(name)…")
        Task {
            let results = await withTaskGroup(of: (Int, Result<StopOutcome, Error>).self) { g in
                for (i, p) in plans.enumerated() { g.addTask { (i, await self.background(q) { watchers ? try s.stopWithWatcher(p) : try s.stop(p, force: force) }) } }
                var out: [(Int, Result<StopOutcome, Error>)] = []
                for await r in g { out.append(r) }
                return out.sorted { $0.0 < $1.0 }
            }
            await refresh()
            var freed: [StopPlan] = [], stubborn: [StopPlan] = [], problems: [String] = []
            for (i, r) in results {
                let port = plans[i].listener.port
                switch r {
                case .success(.stopped), .success(.portFreeProcessAlive): freed.append(plans[i])
                case .success(.stillRunning): stubborn.append(plans[i])
                case .success(.othersRemain(let o)): problems.append("Port \(port) is still used by \(describe(o)).")
                case .success(.retaken(let t)): problems.append("Port \(port) was taken again by \(describe(t.listeners)).")
                case .failure(let e): problems.append("Port \(port): \(e.localizedDescription)")
                }
            }
            if !problems.isEmpty { card = .problem(problems.joined(separator: "\n")) }
            else if !stubborn.isEmpty { card = force ? .problem("Some servers could not be killed.") : .force(stubborn) }
            else {
                let left = freed.contains { $0.watcher.map { ProcessReader.isAlive($0.process.identity) } == true }
                card = .success("Stopped \(name). Free: " + freed.map { String($0.listener.port) }.joined(separator: ", ")
                                + (left ? "\nTheir watchers are still running and may start them again." : ""))
            }
            await watch(freed)
        }
    }

    /// Reports a port that is taken again within 5 seconds, even if the first message was closed meanwhile.
    private func watch(_ plans: [StopPlan]) async {
        let s = stopper, q = workQueue
        await withTaskGroup(of: (Int, Retake?).self) { g in
            for p in plans { g.addTask { (p.listener.port, (try? await self.background(q) { try s.watchForRetake(p) }.get()) ?? nil) } }
            for await (port, r) in g { if let r { await refresh(); show(r, port: port) } }
        }
    }

    private func show(_ r: Retake, port: Int) {
        let text = "Port \(port) was taken again by \(describe(r.listeners))."
        if let w = r.watcher { card = .watcher(message: text + " \(w.name) (PID \(w.process.pid)) restarted it.", w, port: port) }
        else { card = .problem(text) }
    }

    func stopWatcher(_ w: Watcher, port: Int) {
        let s = stopper
        card = .working("Stopping \(w.name)…")
        Task {
            let r = await background(workQueue) { try s.stopWatcher(w, port: port) }
            await refresh()
            switch r {
            case .success(.stopped), .success(.portFreeProcessAlive): card = .success("\(w.name) stopped. Port \(port) is free.")
            case .success(.retaken(let t)): card = .problem("Port \(port) is still used by \(describe(t.listeners)).")
            case .success: card = .problem("Port \(port) is still in use.")
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }

    private func describe(_ l: [Listener]) -> String { l.map { "\($0.title) (\($0.process.name), PID \($0.pid))" }.joined(separator: " and ") }
}
