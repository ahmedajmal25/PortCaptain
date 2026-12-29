import AppKit
import PortCore
import SwiftUI

/// What switching to a group will do, shown before anything happens
struct GroupChange {
    let group: ServerGroup
    /// nil when only stopping
    var starts: [GroupServer]?
    /// The running servers to stop, with the group each belongs to
    var stops: [(from: String, server: GroupServer, plan: StopPlan)] = []
    /// Started earlier, but never opened their port
    var unopened: [GroupServer] = []
    /// Stay up, because another running group or the new one has them too
    var kept: [GroupServer] = []
    /// Their port belongs to something else, which is left alone
    var blocked: [(server: GroupServer, owner: String)] = []
}

struct GroupProgress {
    enum Step { case waiting, busy, ready, kept, failed }
    let title: String
    var text: String
    var lines: [(server: GroupServer, step: Step)]
}

struct GroupFailure { let server: GroupServer, text: String, output: String }

enum GroupState: Equatable { case stopped, partly, running, busy }

/// The group being made or changed
struct GroupDraft {
    struct Server: Identifiable {
        let id: UUID
        var port: String, name: String, folder: String, command: String, settings: String
        var note: String?
        init(_ s: GroupServer, note: String? = nil) {
            id = s.id; port = s.port > 0 ? String(s.port) : ""; name = s.name; folder = s.folder; command = s.command
            settings = CommandWords.join(s.settings); self.note = note
        }
    }
    var original: UUID?
    var name = ""
    var servers: [Server] = []
    /// Ticking projects, or changing the details of those already chosen
    var picking = true
    var root: String?
    var projects: [ProjectSuggestion] = []
    var open: UUID?
    var error: String?
    var confirmDelete = false
}

extension AppModel {
    // MARK: state

    func running(_ s: GroupServer) -> Listener? { rows.first(where: s.matches) }
    func running(_ g: ServerGroup) -> [Listener] { g.servers.compactMap(running) }

    private func isShared(_ s: GroupServer, from g: ServerGroup) -> Bool { serverGroups.contains { $0.id != g.id && $0.servers.contains(where: s.isSame) } }

    /// A group counts as in use when one of its own servers runs, or all of them. A single server that other groups
    /// have too doesn't tell which group is meant.
    func isActive(_ g: ServerGroup) -> Bool {
        !g.servers.isEmpty && g.servers.allSatisfy { running($0) != nil } || g.servers.contains { !isShared($0, from: g) && running($0) != nil }
    }

    func state(_ g: ServerGroup) -> GroupState {
        if busyGroup == g.id { return .busy }
        let n = running(g).count
        if n == 0 { return .stopped }
        if n == g.servers.count { return .running }
        return !isActive(g) && others(g).contains(where: isActive) ? .stopped : .partly
    }
    func others(_ g: ServerGroup) -> [ServerGroup] { serverGroups.filter { $0.id != g.id } }

    func detail(_ g: ServerGroup) -> String {
        let up = running(g), total = g.servers.count
        if busyGroup == g.id { return "\(up.count) of \(total) running" }
        if state(g) == .stopped {
            let names = others(g).filter { o in isActive(o) && g.servers.contains { s in running(s) != nil && o.servers.contains(where: s.isSame) } }.map(\.name)
            return "\(total) server\(total == 1 ? "" : "s")" + (names.isEmpty ? "" : " · \(up.count) shared with \(names.joined(separator: " and "))")
        }
        // Next to "Start missing" there is no room for more.
        if state(g) == .partly { return "\(up.count) of \(total) running" }
        let memory = Dictionary(up.map { ($0.pid, $0.memory ?? 0) }, uniquingKeysWith: { a, _ in a }).values.reduce(0, +)
        return "\(up.count) of \(total) running · \(Format.memory(memory))"
    }

    /// For a closed row: the one branch all of its projects are on, or how many there are
    func branches(_ g: ServerGroup) -> String? {
        let names = Set(g.servers.compactMap { s -> String? in if case .branch(let b)? = checkouts[s.folder] { return b }; return nil })
        return names.count > 1 ? "\(names.count) branches" : names.first
    }

    // MARK: stopping and switching

    func askStop(_ g: ServerGroup) {
        // Another group needs a shared server only while more of that group runs than what is being stopped here.
        let inUse = others(g).filter { o in isActive(o) && o.servers.contains { s in running(s) != nil && !g.servers.contains(where: s.isSame) } }
        ask(GroupChange(group: g), stopping: [g]) { s in inUse.contains { $0.servers.contains(where: s.isSame) } }
    }

    func askSwitch(to g: ServerGroup) {
        var c = GroupChange(group: g)
        c.starts = g.servers.filter { running($0) == nil }
        ask(c, stopping: others(g).filter(isActive)) { s in g.servers.contains(where: s.isSame) }
    }

    private func ask(_ change: GroupChange, stopping groups: [ServerGroup], keep: @escaping (GroupServer) -> Bool) {
        guard !busy else { return }
        var c = change, targets: [(from: String, server: GroupServer, listener: Listener)] = [], seen: [GroupServer] = []
        for g in groups { for s in g.servers where !seen.contains(where: s.isSame) {
            seen.append(s)
            if let l = running(s) { if keep(s) { c.kept.append(s) } else { targets.append((g.name, s, l)) } }
            else if !keep(s), leftover(s) != nil { c.unopened.append(s) }
        } }
        let closing = Set(targets.map(\.listener.id))
        for s in c.starts ?? [] {
            if let l = rows.first(where: { $0.port == s.port && !closing.contains($0.id) }) { c.blocked.append((s, l.title)) }
        }
        if targets.isEmpty, c.unopened.isEmpty, c.starts == nil {
            card = .problem("The running servers of \(c.group.name) also belong to another running group, so they stay on. Stop that group to stop them.")
            return
        }
        let s = stopper, stay = Set(rows.filter { !closing.contains($0.id) }.map(\.pid)), list = targets.map(\.listener), base = c
        Task {
            switch await background(workQueue, { try list.map { try s.plan($0, restartable: true) } }) {
            case .failure(let e): card = .problem(e.localizedDescription)
            case .success(let plans):
                var c = base
                c.stops = zip(targets, plans).map { t, p in
                    var p = p
                    // A watcher that also runs a server which stays must not be stopped.
                    if p.watcher?.willStop.contains(where: { stay.contains($0.pid) }) == true { p.watcher = nil }
                    return (t.from, t.server, p)
                }
                card = .group(c)
            }
        }
    }

    func run(_ c: GroupChange) {
        let s = stopper, q = workQueue, name = c.group.name
        busyGroup = c.group.id
        card = .progress(GroupProgress(title: c.starts == nil ? "Stopping \(name)" : "Switching to \(name)", text: "Stopping \(c.stops.count + c.unopened.count) server\(c.stops.count + c.unopened.count == 1 ? "" : "s").",
                                       lines: (c.stops.map(\.server) + c.unopened).map { ($0, .busy) }))
        Task {
            defer { busyGroup = nil }
            var problems: [String] = [], stubborn: [StopPlan] = []
            await withTaskGroup(of: (Int, Result<StopOutcome, Error>).self) { g in
                for (i, t) in c.stops.enumerated() { g.addTask { (i, await self.background(q) { try s.stopWithWatcher(t.plan) }) } }
                for await (i, r) in g {
                    let t = c.stops[i]
                    var ok = false
                    switch r {
                    case .success(.stopped), .success(.portFreeProcessAlive): ok = true; launched[t.server.key] = nil
                    case .success(.stillRunning): stubborn.append(t.plan)
                    case .success(.othersRemain(let o)): problems.append("Port \(t.server.port) is still used by \(o.map(\.title).joined(separator: " and ")).")
                    case .success(.retaken(let x)): problems.append("Port \(t.server.port) was taken again by \(x.listeners.map(\.title).joined(separator: " and ")).")
                    case .failure(let e): problems.append("\(t.server.name): \(e.localizedDescription)")
                    }
                    mark(t.server, ok ? .ready : .failed)
                }
            }
            for t in c.unopened { mark(t, await stopLeftover(t) ? .ready : .failed) }
            await refresh()
            // Nothing is started on top of servers that didn't stop.
            let unchanged = c.starts == nil ? "" : "\n\(name) was not started."
            if !problems.isEmpty { card = .problem(problems.joined(separator: "\n") + unchanged); return }
            if !stubborn.isEmpty { card = .force(stubborn); return }
            guard c.starts != nil else {
                let ports = c.stops.map(\.server.port).sorted()
                card = .success("Stopped \(name)" + (ports.isEmpty ? "" : "\n" + Self.list(ports) + (ports.count == 1 ? " is free" : " are free")))
                return
            }
            await launch(c.group, title: "Switching to \(name)")
        }
    }

    // MARK: starting

    /// Starts what isn't running yet. Nothing is stopped.
    func start(_ g: ServerGroup) {
        guard !busy else { return }
        busyGroup = g.id
        card = .progress(GroupProgress(title: "Starting \(g.name)", text: "Getting ready.", lines: g.servers.map { ($0, running($0) == nil ? .waiting : .kept) }))
        Task { defer { busyGroup = nil }; await launch(g, title: "Starting \(g.name)") }
    }

    private func launch(_ g: ServerGroup, title: String) async {
        await refresh()
        let missing = g.servers.filter { running($0) == nil }, sc = scanner, q = workQueue, wait = startTimeout
        card = .progress(GroupProgress(title: title, text: "", lines: g.servers.map { s in (s, missing.contains(s) ? .busy : .kept) }))
        for s in missing { startedHere[s.port] = Date() }
        guard case .success(let environment) = await background(q, { LoginShell.environment() }) else { return }
        var failures: [GroupFailure] = []
        await withTaskGroup(of: (GroupServer, GroupFailure?).self) { tasks in
            for s in missing {
                if let l = rows.first(where: { $0.port == s.port }) {
                    failures.append(GroupFailure(server: s, text: "Port \(s.port) is used by \(l.title). It was left alone.", output: "")); mark(s, .failed); continue
                }
                tasks.addTask {
                    // An earlier try that still runs without having opened its port would get in the way.
                    guard await self.stopLeftover(s) else { return (s, GroupFailure(server: s, text: "An earlier start is still running and could not be stopped.", output: "")) }
                    let r = await self.background(q) { () -> (Launch, Launch.Outcome) in
                        let l = try s.launch(environment: environment)
                        return (l, try l.start(scanner: sc, timeout: wait) { id in DispatchQueue.main.async { MainActor.assumeIsolated { self.launched[s.key] = id } } })
                    }
                    switch r {
                    case .success((_, .running)): return (s, nil)
                    case .success((let l, .waiting)): return (s, GroupFailure(server: s, text: "Started, but port \(s.port) isn't open yet. It may still be building, or it reported an error:", output: l.lastOutput()))
                    case .success((_, .otherPort(let p))): return (s, GroupFailure(server: s, text: "Opened port \(p) instead of \(s.port). Change the port here, or in the project.", output: ""))
                    case .success((_, .ended(let out))): return (s, GroupFailure(server: s, text: "Ended right after the start:", output: out))
                    case .failure(let e): return (s, GroupFailure(server: s, text: e.localizedDescription, output: ""))
                    }
                }
            }
            for await (s, f) in tasks { if let f { failures.append(f) }; mark(s, f == nil ? .ready : .failed) }
        }
        await refresh()
        if failures.isEmpty {
            card = .success("\(g.name) is running\n" + Self.list(g.servers.map(\.port).sorted()))
        } else {
            card = .groupProblem(g, failures.sorted { $0.server.port < $1.server.port })
        }
    }

    private func mark(_ s: GroupServer, _ step: GroupProgress.Step) {
        guard case .progress(var p) = card, let i = p.lines.firstIndex(where: { $0.server.id == s.id }) else { return }
        p.lines[i].step = step
        card = .progress(p)
    }

    /// Something started from here that still runs without having opened its port
    private func leftover(_ s: GroupServer) -> ProcessIdentity? { launched[s.key].flatMap { ProcessReader.isAlive($0) ? $0 : nil } }

    private func stopLeftover(_ s: GroupServer) async -> Bool {
        guard let id = leftover(s) else { launched[s.key] = nil; return true }
        let st = stopper, port = s.port
        _ = await background(workQueue) { try st.stopLeftover(id, port: port) }
        guard !ProcessReader.isAlive(id) else { return false }
        launched[s.key] = nil
        return true
    }

    func openLog(_ s: GroupServer) { NSWorkspace.shared.open(URL(fileURLWithPath: "\(Launch.logFolder)/port-\(s.port).log")) }
    static func list(_ ports: [Int]) -> String { (ports.count == 1 ? "Port " : "Ports ") + ports.map(String.init).joined(separator: ", ") }

    // MARK: making and changing

    func newGroup() {
        card = nil
        draft = GroupDraft(root: projectsFolder())
        findProjects()
    }
    func edit(_ g: ServerGroup) {
        card = nil
        draft = GroupDraft(original: g.id, name: g.name, servers: g.servers.map { GroupDraft.Server($0) }, picking: false, root: projectsFolder())
    }
    func pickMore() { draft?.picking = true; draft?.error = nil; findProjects() }

    /// Where most known projects are
    private func projectsFolder() -> String? {
        if let saved = defaults.string(forKey: "projectsFolder"), FileManager.default.fileExists(atPath: saved) { return saved }
        let parents = (serverGroups.flatMap(\.servers).map(\.folder) + devServers.compactMap { $0.project?.root }).map { ($0 as NSString).deletingLastPathComponent }
        return Dictionary(grouping: parents, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }

    private func findProjects() {
        guard let root = draft?.root else { return }
        Task {
            if case .success(let p) = await background(workQueue, { ProjectFinder.projects(in: root) }), draft?.root == root { draft?.projects = p }
        }
    }

    func isPicked(_ p: ProjectSuggestion) -> Bool { draft?.servers.contains { $0.folder == p.folder } == true }

    func toggle(_ p: ProjectSuggestion) {
        guard draft != nil else { return }
        draft?.error = nil
        if isPicked(p) { draft?.servers.removeAll { $0.folder == p.folder }; return }
        let (port, note) = freePort(for: p)
        draft?.servers.append(GroupDraft.Server(GroupServer(port: port ?? 0, name: p.name, folder: p.folder, command: p.command), note: note))
    }

    /// The project's own port, or another one if a different project in some group already has it.
    func freePort(for p: ProjectSuggestion) -> (Int?, String?) {
        guard let port = p.port else { return (nil, nil) }
        let elsewhere = serverGroups.filter { $0.id != draft?.original }
        func owner(_ n: Int) -> String? {
            elsewhere.first { $0.servers.contains { $0.port == n && $0.folder != p.folder } }?.name
                ?? (draft?.servers.contains { $0.port == String(n) && $0.folder != p.folder } == true ? "this group" : nil)
        }
        guard let first = owner(port) else { return (port, nil) }
        // A port in the start command or in a .env file was chosen on purpose, so it is only pointed out.
        guard !p.fixedPort, p.source?.hasPrefix("the default") == true else { return (port, "also in \(first)") }
        let next = stride(from: port + 10, to: 65_000, by: 10).first { owner($0) == nil }
        return (next ?? port, "\(port) is used by \(first)")
    }

    func useRunning() {
        let list = devServers, siblings = Set(draft?.projects.map(\.folderName) ?? [])
        Task {
            guard case .success(let found) = await background(workQueue, { list.compactMap { ProjectFinder.server(from: $0, among: Array(siblings)) } }), draft != nil else { return }
            draft?.servers = found.sorted { $0.port < $1.port }.map { GroupDraft.Server($0) }
            draft?.picking = false
        }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Choose"
        p.message = "Choose a project, or the folder that holds your projects."
        if let r = draft?.root { p.directoryURL = URL(fileURLWithPath: r, isDirectory: true) }
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let path = p.url?.path, draft != nil else { return }
        if let one = ProjectFinder.suggestion(path) { if !isPicked(one) { toggle(one) } }
        else { draft?.root = path; draft?.projects = []; defaults.set(path, forKey: "projectsFolder"); findProjects() }
    }

    func saveDraft() {
        guard var d = draft else { return }
        do {
            let g = try check(&d)
            var all = serverGroups
            if let i = all.firstIndex(where: { $0.id == g.id }) { all[i] = g } else { all.append(g) }
            try groupStore?.save(all)
            serverGroups = all; draft = nil; tab = .groups
            Task { await readBranches() }
        } catch { d.error = error.localizedDescription; draft = d }
    }

    private func check(_ d: inout GroupDraft) throws -> ServerGroup {
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StopError.failed("Give the group a name.") }
        guard !serverGroups.contains(where: { $0.id != d.original && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw StopError.failed("There is already a group named \(name).") }
        guard !d.servers.isEmpty else { throw StopError.failed("Choose at least one project.") }
        var servers: [GroupServer] = []
        for s in d.servers {
            func fail(_ why: String) -> Error { d.picking = false; d.open = s.id; return StopError.failed("\(s.name): \(why)") }
            guard let port = Int(s.port.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) else { throw fail("Enter its port.") }
            if let twin = servers.first(where: { $0.port == port }) { throw fail("\(twin.name) already uses port \(port) in this group.") }
            let command = s.command.trimmingCharacters(in: .whitespaces)
            var settings: [String] = []
            do {
                guard try CommandWords.split(command).contains(where: { !CommandWords.isSetting($0) }) else { throw StopError.failed("Enter the command that starts it.") }
                settings = try CommandWords.split(s.settings, plain: true)
            } catch { throw fail(error.localizedDescription) }
            guard settings.allSatisfy(CommandWords.isSetting) else { throw fail("Write settings as NAME=value, with a space between them.") }
            let title = s.name.trimmingCharacters(in: .whitespaces)
            servers.append(GroupServer(id: s.id, port: port, name: title.isEmpty ? (s.folder as NSString).lastPathComponent : title, folder: s.folder, command: command, settings: settings))
        }
        return ServerGroup(id: d.original ?? UUID(), name: name, servers: servers.sorted { $0.port < $1.port })
    }

    /// Forgets the group. Its servers and folders are not touched.
    func deleteDraft() {
        guard let id = draft?.original else { return }
        do { let all = serverGroups.filter { $0.id != id }; try groupStore?.save(all); serverGroups = all; draft = nil }
        catch { draft?.error = error.localizedDescription }
    }
}

extension GroupServer { var key: String { "\(port) \(folder)" } }
