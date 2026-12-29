import AppKit
import Carbon.HIToolbox
import PortCore
import ServiceManagement
import SwiftUI

/// The panel at the top of the window: one question or result at a time.
enum Card {
    case confirm(StopPlan)
    case confirmDatabase(StopPlan)
    case confirmRestart(StopPlan)
    case confirmGroup(title: String, name: String, plans: [StopPlan])
    case working(String)
    case force([StopPlan])
    case watcher(message: String, Watcher, port: Int)
    /// Not started again, because part of the old command still runs. The message holds other problems, if any.
    case leftovers([Leftover], message: String)
    case group(GroupChange)
    case progress(GroupProgress)
    case groupProblem(ServerGroup, [GroupFailure])
    /// The first line is the result, further lines are details.
    case success(String)
    case problem(String)
}

struct Leftover {
    let server: Stopped
    let process: Watcher
}

/// A server that was stopped here and can be started again. Forgotten when the app quits.
struct Stopped: Identifiable {
    let listener: Listener
    let launch: Launch
    let at = Date()
    var id: String { listener.id }
}

enum Tab: String { case running, groups }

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
    @Published var stopped: [Stopped] = []
    @Published var serverGroups: [ServerGroup] = []
    @Published var tab = Tab.running { didSet { if tab != oldValue { defaults.set(tab.rawValue, forKey: "tab") } } }
    /// Groups whose servers are hidden
    @Published var collapsed: Set<UUID> = []
    /// The branch of each folder in a group, also while nothing runs there
    @Published var checkouts: [String: Checkout] = [:]
    @Published var draft: GroupDraft?
    @Published var busyGroup: UUID?
    @Published var envPanel: EnvPanel?
    /// Env files that changed after a server started, by row
    @Published var envChanged: [String: [String]] = [:]
    /// Replaced in tests, so they never open a real editor
    var openInEditor: @Sendable (_ folder: String, _ file: String) throws -> String = Editor.open
    /// Started from a group here, to find those that never opened their port
    var launched: [String: ProcessIdentity] = [:]
    /// When a port was last given to a server started from here
    var startedHere: [Int: Date] = [:]
    let groupStore: GroupStore?
    let defaults: UserDefaults
    /// Several services building at once need longer than one.
    var startTimeout: TimeInterval = 60
    @Published private(set) var hotKeyOn = false
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered

    let scanner = PortScanner()
    let stopper: Stopper
    private let scanQueue = DispatchQueue(label: "portcaptain.scan", qos: .utility)
    let workQueue = DispatchQueue(label: "portcaptain.work", qos: .userInitiated, attributes: .concurrent)
    /// Where the content is on screen right now: under the icon, or in the shortcut's window
    private var places: Set<String> = []
    private var visible: Bool { !places.isEmpty }
    private lazy var shortcutWindow = ShortcutWindow(model: self)
    private var loop: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init(groupStore: GroupStore = GroupStore(), defaults: UserDefaults = .standard) {
        self.groupStore = groupStore; self.defaults = defaults
        stopper = Stopper(scanner: scanner)
        do { serverGroups = try groupStore.load() } catch { card = .problem(error.localizedDescription) }
        tab = defaults.string(forKey: "tab").flatMap(Tab.init) ?? .running
        loginStatus = SMAppService.mainApp.status
        if UserDefaults.standard.bool(forKey: "hotKey") { setHotKey(true) }
        restartLoop()
    }

    /// Fixed data for screenshots, without any scanning.
    init(preview: [Listener], error: String? = nil) {
        groupStore = nil; defaults = .standard
        stopper = Stopper(scanner: scanner)
        rows = preview; loaded = true; self.error = error; updated = Date()
    }

    // MARK: scanning

    func setVisible(_ v: Bool, place: String = "menu") {
        let before = visible
        if v { places.insert(place) } else { places.remove(place) }
        guard visible != before else { return }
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

    func background<T: Sendable>(_ q: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { c in q.async { c.resume(returning: Result { try work() }) } }
    }

    private func track() async { let s = scanner; _ = await background(scanQueue) { s.trackOrigins() } }

    /// Always a scan that begins now. One that is already under way may show what was there before a stop or start.
    func refresh() async {
        while scanning {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        scanning = true
        let s = scanner
        let result = await background(scanQueue) { () -> ([Listener], [String: [String]]) in
            let r = try s.scan()
            return (r, Dictionary(r.map { ($0.id, EnvFile.changed(since: $0)) }.filter { !$1.isEmpty }, uniquingKeysWith: { a, _ in a }))
        }
        scanning = false
        loaded = true
        switch result {
        case .success(let (r, changed)): rows = r; envChanged = changed; error = nil; updated = Date()
        case .failure(let e): error = e.localizedDescription
        }
        checkSearchedPort()
        await readBranches()
    }

    /// Reads which branch is checked out, without running git.
    func readBranches() async {
        let folders = Set(serverGroups.flatMap(\.servers).map(\.folder))
        let found = await background(scanQueue) { () -> [String: Checkout] in
            let d = ProjectDetector()
            return Dictionary(uniqueKeysWithValues: folders.map { ($0, d.checkout(folder: $0)) })
        }
        if case .success(let c) = found, c != checkouts { checkouts = c }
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

    var listed: [ListenerGroup] { ListenerGroup.make(visibleRows) }

    /// Hidden while something uses the port again. Servers of a group are started from the group.
    var recentlyStopped: [Stopped] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return stopped.filter { s in
            !rows.contains { $0.port == s.listener.port } && !serverGroups.contains { $0.servers.contains { $0.matches(s.listener) } }
                && (q.isEmpty || String(s.listener.port).hasPrefix(q) || s.listener.title.localizedCaseInsensitiveContains(q))
        }
    }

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
    func show(toast t: String, ok: Bool = false) {
        toast = (t, ok)
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { toast = nil } }
    }
    func address(_ l: Listener) -> String {
        let local = l.addresses.contains { ["0.0.0.0", "::", "::1"].contains($0) || $0.hasPrefix("127.") }
        let host = local ? "localhost" : l.addresses.first.map { $0.contains(":") ? "[\($0)]" : $0 } ?? "localhost"
        return "http://\(host):\(l.port)"
    }
    func openBrowser(_ l: Listener) { if let u = URL(string: address(l)) { NSWorkspace.shared.open(u) } }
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
    func setHotKey(_ on: Bool) {
        HotKey.pressed = { [weak self] in self?.shortcutWindow.toggle() }
        hotKeyOn = HotKey.set(on)
        UserDefaults.standard.set(hotKeyOn, forKey: "hotKey")
        if on, !hotKeyOn { card = .problem("Another app already uses \(HotKey.label).") }
    }
    func setLaunchAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { card = .problem("Launch at login could not be changed: \(error.localizedDescription)") }
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .requiresApproval {
            card = .problem("macOS needs your approval: System Settings > General > Login Items, then turn on PortCaptain.")
        }
    }

    // MARK: stopping

    var busy: Bool { switch card { case .working, .progress: return true; default: return busyGroup != nil } }

    func askStop(_ l: Listener) {
        let s = stopper
        Task {
            switch await background(workQueue, { try s.plan(l, restartable: true) }) {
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
            switch await background(workQueue, { try targets.map { try s.plan($0, restartable: true) } }) {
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
            case .success(.portFreeProcessAlive): remember(plan); card = .success("Port \(l.port) is free. PID \(l.pid) is still finishing its work.")
            case .success(.retaken(let t)): show(t, port: l.port)
            case .success(.stopped(let idle)):
                remember(plan)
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
                case .success(.stopped), .success(.portFreeProcessAlive): freed.append(plans[i]); remember(plans[i])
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
                card = .success(Self.allStopped(name, freed.map(\.listener)) + (left ? "\nTheir watchers are still running and may start them again." : ""))
            }
            await watch(freed)
        }
    }

    /// Reports a port that is taken again within 5 seconds, even if the first message was closed meanwhile.
    private func watch(_ plans: [StopPlan]) async {
        let s = stopper, q = workQueue, began = Date()
        await withTaskGroup(of: (Int, Retake?).self) { g in
            for p in plans { g.addTask { (p.listener.port, (try? await self.background(q) { try s.watchForRetake(p) }.get()) ?? nil) } }
            for await (port, r) in g {
                // Started again from here in the meantime, so that is no surprise.
                guard let r, startedHere[port].map({ $0 < began }) != false else { continue }
                await refresh(); show(r, port: port)
            }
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

    // MARK: starting again

    private func remember(_ p: StopPlan) {
        // With its watcher still running, the server is not really stopped.
        guard let launch = p.launch, p.watcher.map({ ProcessReader.isAlive($0.process.identity) }) != true else { return }
        stopped.removeAll { $0.listener.port == p.listener.port }
        stopped.insert(Stopped(listener: p.listener, launch: launch), at: 0)
        stopped = Array(stopped.prefix(20))
    }

    func askRestart(_ l: Listener) {
        let s = stopper
        Task {
            switch await background(workQueue, { try s.plan(l, restartable: true) }) {
            case .success(let p) where p.launch == nil:
                card = .problem("\(l.title) can't be restarted from here, because its original command isn't fully visible or also runs other things. Nothing was stopped.")
            case .success(let p): card = .confirmRestart(p)
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }

    func restart(_ plan: StopPlan) {
        guard let launch = plan.launch else { return }
        let l = plan.listener, s = stopper
        card = .working("Restarting \(l.title)…")
        Task {
            switch await background(workQueue, { try s.stopWithWatcher(plan) }) {
            case .success(.stopped), .success(.portFreeProcessAlive): remember(plan); await start([Stopped(listener: l, launch: launch)])
            case .success: await refresh(); card = .problem("\(l.title) did not stop cleanly, so it was not started again. Use Kill to end it first.")
            case .failure(let e): await refresh(); card = .problem(e.localizedDescription)
            }
        }
    }

    func startAgain(_ list: [Stopped]) {
        card = .working(list.count == 1 ? "Starting \(list[0].listener.title)…" : "Starting \(list.count) servers…")
        Task { await start(list) }
    }

    /// Stops what is left of the old commands, exactly as shown in the question, then starts the servers.
    func startAgain(stopping list: [Leftover]) {
        let s = stopper, q = workQueue
        card = .working("Stopping what is left…")
        Task {
            var problems: [String] = []
            for l in list {
                let port = l.server.listener.port
                switch await background(q, { try s.stopWatcher(l.process, port: port) }) {
                case .failure(StopError.changed): break // ended by itself meanwhile
                case .failure(let e): problems.append("\(l.server.listener.title): \(e.localizedDescription)")
                case .success: break // the start checks again that it is gone and the port is free
                }
            }
            guard problems.isEmpty else { await refresh(); card = .problem(problems.joined(separator: "\n")); return }
            await start(list.map(\.server))
        }
    }

    private func start(_ list: [Stopped]) async {
        for s in list { startedHere[s.listener.port] = Date() }
        let sc = scanner, q = workQueue
        let results = await withTaskGroup(of: (Int, Result<Launch.Outcome, Error>).self) { g in
            for (i, s) in list.enumerated() { g.addTask { (i, await self.background(q) { try s.launch.start(scanner: sc) }) } }
            var out: [(Int, Result<Launch.Outcome, Error>)] = []
            for await r in g { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        await refresh()
        var running: [Listener] = [], problems: [String] = [], leftovers: [Leftover] = []
        for (i, r) in results {
            let l = list[i].listener
            switch r {
            case .success(.running): running.append(l); stopped.removeAll { $0.listener.port == l.port }
            case .success(.waiting): problems.append("\(l.title) was started, but port \(l.port) isn't open yet. It may still be building.")
            case .success(.otherPort(let p)): problems.append("\(l.title) opened port \(p) instead of \(l.port).")
            case .success(.ended(let out)): problems.append("\(l.title) ended right after the start." + (out.isEmpty ? "" : "\n" + out))
            case .failure(StopError.leftover(_, let w)): leftovers.append(Leftover(server: list[i], process: w))
            case .failure(let e): problems.append("\(l.title): \(e.localizedDescription)")
            }
        }
        if !running.isEmpty, !(problems.isEmpty && leftovers.isEmpty) { problems.append(running.count == 1 ? "\(running[0].title) is running again." : "The other \(running.count) servers are running again.") }
        if !leftovers.isEmpty { card = .leftovers(leftovers, message: problems.joined(separator: "\n")); return }
        card = problems.isEmpty ? .success(Self.runningAgain(running)) : .problem(problems.joined(separator: "\n"))
    }

    static func runningAgain(_ l: [Listener]) -> String {
        l.count == 1 ? "\(l[0].title) is running again\nPort \(l[0].port)" : "\(l.count) servers are running again\n" + ports(l)
    }
    static func allStopped(_ name: String, _ l: [Listener]) -> String { "Stopped \(name)\n" + ports(l) + (l.count == 1 ? " is free" : " are free") }
    private static func ports(_ l: [Listener]) -> String { list(l.map(\.port).sorted()) }

    private func describe(_ l: [Listener]) -> String { l.map { "\($0.title) (\($0.process.name), PID \($0.pid))" }.joined(separator: " and ") }
}

/// The keyboard shortcut that opens the window from anywhere. Needs no Accessibility permission.
@MainActor enum HotKey {
    static let label = "⌥⌘P"
    static var pressed: (() -> Void)?
    private static var key: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    /// Returns whether the shortcut is on afterwards.
    static func set(_ on: Bool) -> Bool {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        guard on else { return false }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.pressed?() } }
                return noErr
            }, 1, &type, nil, &handler)
        }
        return RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(cmdKey | optionKey), EventHotKeyID(signature: 0x50434150, id: 1),
                                   GetApplicationEventTarget(), 0, &key) == noErr
    }
}

/// The same content as under the menu bar icon, for the shortcut. macOS offers no way to open that window from code.
@MainActor final class ShortcutWindow: NSPanel, NSWindowDelegate {
    init(model: AppModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "PortCaptain"
        level = .floating; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false; isOpaque = false; backgroundColor = .clear; hasShadow = true
        let content = ContentView(model: model, place: "shortcut")
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.15)))
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] h in
                // Not during the layout that reported the size: resizing right there can crash AppKit.
                DispatchQueue.main.async { self?.fit(h) }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        contentView = host
        delegate = self
    }
    override var canBecomeKey: Bool { true }

    /// Grows and shrinks downwards, the top stays where it is.
    private func fit(_ height: CGFloat) {
        guard height > 0, height != frame.height else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height), display: true)
        invalidateShadow()
    }

    func toggle() {
        if isVisible { orderOut(nil); return }
        let mouse = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else { return }
        setFrameTopLeftPoint(NSPoint(x: area.midX - frame.width / 2, y: area.maxY - 60))
        makeKeyAndOrderFront(nil)
    }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
}
