import Darwin
import Foundation

public enum StopError: LocalizedError {
    /// PortCaptain will not stop this
    case refused(String)
    /// The process or port is no longer what was shown
    case changed(String)
    case failed(String)
    /// Not started again, because this part of the old command still runs. It may be stopped first.
    case leftover(String, Watcher)
    public var errorDescription: String? {
        switch self { case .refused(let m), .changed(let m), .failed(let m), .leftover(let m, _): return m }
    }
}

/// What the user agreed to stop. Holds the parents as they were before the stop, to recognise a restart later.
public struct StopPlan: Sendable {
    public let listener: Listener
    public let ancestors: [ProcessSummary]
    /// Other ports the same process listens on, which close too
    public let otherPorts: [Int]
    /// Unrelated processes already on this port, which stay
    public let neighbours: Set<ProcessIdentity>
    /// A watcher such as nodemon above this server, which could start it again
    public var watcher: Watcher?
    /// How to start it again. nil if its command can't be repeated with certainty.
    public var launch: Launch?
    var targets: [ProcessSummary] { [listener.process] + listener.workers }
}

public struct Watcher: Sendable {
    public let process: ProcessSummary
    /// The watcher and everything below it: exactly what stopping it will stop
    public let willStop: [ProcessSummary]

    static let tools: Set<String> = ["nodemon", "ts-node-dev", "tsnd", "watchexec", "cargo-watch", "entr", "air", "reflex", "pm2"]

    /// Options that make a program watch files and start its server again, such as "--watch-path=./src"
    static func option(_ args: [String]) -> String? {
        args.lazy.map { String($0.prefix { $0 != "=" }) }.first { ["--watch", "--watch-path", "--reload"].contains($0) }
    }

    /// The tool a person would recognise: "nodemon" instead of the "node" that runs it.
    public var name: String {
        let words = process.args.prefix(3).map { w -> String in
            let b = (w as NSString).lastPathComponent
            return b.hasSuffix(".js") ? String(b.dropLast(3)) : b
        }
        if let tool = words.first(where: Self.tools.contains) { return tool }
        if process.command.hasPrefix("PM2 ") { return "pm2" }
        if words.contains("tsx"), process.args.contains("watch") { return "tsx watch" }
        if let option = Self.option(process.args) { return process.name + " " + option }
        // A script restarting its server in a loop: "bash run.sh"
        if words.count > 1, SessionClassifier.shells.contains(process.name), !words[1].hasPrefix("-") { return process.name + " " + words[1] }
        return process.name
    }
}

public enum StopOutcome: Sendable {
    /// The port was tested and is free. `idleWatcher` is still running and may start the server again.
    case stopped(idleWatcher: Watcher?)
    /// The port is free but the process is still finishing work
    case portFreeProcessAlive
    /// Stopped, but these other processes were on the port before and still are
    case othersRemain([Listener])
    /// Still running after SIGTERM. Force Kill is the next option.
    case stillRunning
    case retaken(Retake)
}

public struct Retake: Sendable {
    public let listeners: [Listener]
    public let watcher: Watcher?
}

/// Blocking calls, use off the main thread.
public final class Stopper: Sendable {
    let scanner: PortScanner
    let send: @Sendable (Int32, Int32) -> Int32

    public init(scanner: PortScanner) { self.scanner = scanner; send = { kill($0, $1) } }
    /// Tests pass their own `send` to prove that no signal is sent.
    init(scanner: PortScanner, send: @escaping @Sendable (Int32, Int32) -> Int32) { self.scanner = scanner; self.send = send }

    /// - Parameter restartable: also note how the server was started, to start it again later
    public func plan(_ l: Listener, restartable: Bool = false) throws -> StopPlan {
        let raw = try scanner.sockets()
        let mine = Set([l.pid] + l.workers.map(\.pid))
        let others = Set(raw.filter { $0.port == l.port && !mine.contains($0.pid) }.compactMap { ProcessReader.identity($0.pid) })
        let ancestors = ProcessReader.ancestors(of: l.pid)
        return StopPlan(listener: l, ancestors: ancestors,
                        otherPorts: Set(raw.filter { $0.pid == l.pid && $0.port != l.port }.map(\.port)).sorted(), neighbours: others, watcher: runningWatcher(ancestors),
                        launch: restartable ? Launch.capture(l, ancestors: ancestors) : nil)
    }

    // MARK: safety

    /// Hard rules that hold for every signal PortCaptain sends.
    static func refusal(_ p: ProcessSummary) -> String? {
        if p.pid <= 1 { return "PortCaptain never stops macOS itself." }
        if p.uid != getuid() { return "\(p.name) belongs to another user." }
        if p.pid == getpid() || ProcessReader.ancestors(of: getpid()).contains(where: { $0.pid == p.pid }) {
            return "\(p.name) is running PortCaptain itself."
        }
        if let t = SessionClassifier.tool(path: p.path, args: p.args) { return "\(p.name) (PID \(p.pid)) is a running \(t.rawValue) session." }
        if SessionClassifier.isInteractiveShell(p) { return "\(p.name) (PID \(p.pid)) is a terminal session." }
        return nil
    }

    /// Re-reads the process and the port right before a signal: same PID, same start time, still on that port.
    private func verified(_ plan: StopPlan, _ targets: [ProcessSummary]) throws -> [ProcessSummary] {
        guard plan.listener.kind == .dev || plan.listener.kind == .database else {
            throw StopError.refused(plan.listener.whyNotStoppable ?? "This can't be stopped by PID.")
        }
        let port = plan.listener.port
        let owners = Set(try scanner.sockets(port: port).map(\.pid))
        let ok = targets.filter { owners.contains($0.pid) }.compactMap { t -> ProcessSummary? in
            guard let now = ProcessReader.summary(t.pid), now.identity == t.identity else { return nil }
            return now
        }
        guard !ok.isEmpty else {
            throw StopError.changed("Nothing was stopped: PID \(plan.listener.pid) is no longer the process on port \(port).")
        }
        if let why = ok.lazy.compactMap(Self.refusal).first { throw StopError.refused(why) }
        return ok
    }

    private func signal(_ p: ProcessSummary, _ sig: Int32) throws {
        guard ProcessReader.isAlive(p.identity) else { return }
        if send(p.pid, sig) != 0, errno != ESRCH { throw StopError.failed("Could not stop \(p.name) (PID \(p.pid)): \(String(cString: strerror(errno)))") }
    }

    // MARK: stop

    /// SIGTERM to the server, or SIGKILL to the server and the workers still on the port.
    public func stop(_ plan: StopPlan, force: Bool = false, grace: TimeInterval = 3) throws -> StopOutcome {
        if force {
            for t in try verified(plan, plan.targets) { try signal(t, SIGKILL) }
        } else {
            for t in try verified(plan, [plan.listener.process]) { try signal(t, SIGTERM) }
        }
        return try outcome(plan, grace: grace)
    }

    public func stopContainer(_ plan: StopPlan) throws -> StopOutcome {
        guard let c = plan.listener.container else { throw StopError.refused(plan.listener.whyNotStoppable ?? "No container found.") }
        guard Docker.containersByPort()[plan.listener.port]?.id == c.id else {
            throw StopError.changed("Nothing was stopped: container \(c.name) no longer uses port \(plan.listener.port).")
        }
        let r = try Docker.stop(c)
        guard r.status == 0, !r.timedOut else { throw StopError.failed("docker stop failed: \(r.err.prefix(300))") }
        return try serviceOutcome(plan)
    }

    public func stopBrewService(_ plan: StopPlan) throws -> StopOutcome {
        guard let s = plan.listener.brewService else { throw StopError.refused("This is not a Homebrew service.") }
        _ = try verified(plan, [plan.listener.process])
        let r = try Brew.stopService(s)
        guard r.status == 0, !r.timedOut else { throw StopError.failed("brew services stop failed: \(r.err.prefix(300))") }
        return try serviceOutcome(plan)
    }

    private func serviceOutcome(_ plan: StopPlan) throws -> StopOutcome {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if try scanner.sockets(port: plan.listener.port).isEmpty, PortProbe.test(plan.listener.port) == .free { return .stopped(idleWatcher: nil) }
            usleep(200_000)
        }
        let now = try scanner.scan(port: plan.listener.port)
        if now.isEmpty { throw StopError.failed(Self.hiddenOwner(plan.listener.port)) }
        return .retaken(Retake(listeners: now, watcher: nil))
    }

    private func outcome(_ plan: StopPlan, grace: TimeInterval) throws -> StopOutcome {
        let port = plan.listener.port, end = Date().addingTimeInterval(grace)
        let mine = Set(plan.targets.map(\.identity))
        while true {
            let last = Date() >= end
            let alive = plan.targets.contains { ProcessReader.isAlive($0.identity) }
            if !alive || last {
                let holders = Set(try scanner.sockets(port: port).map(\.pid)).compactMap(ProcessReader.identity)
                let new = holders.filter { !mine.contains($0) && !plan.neighbours.contains($0) }
                if holders.contains(where: mine.contains) {
                    if last { return .stillRunning }
                } else if !new.isEmpty {
                    if let r = try retake(plan) { return .retaken(r) }
                } else if !holders.isEmpty {
                    return .othersRemain(try scanner.scan(port: port))
                } else if PortProbe.test(port) != .inUse {
                    return alive ? .portFreeProcessAlive : .stopped(idleWatcher: runningWatcher(plan.ancestors))
                } else if last {
                    throw StopError.failed(Self.hiddenOwner(port))
                }
                if last { return .stillRunning }
            }
            usleep(100_000)
        }
    }

    public static func hiddenOwner(_ port: Int) -> String {
        "Port \(port) is in use, but macOS doesn't show by what. It probably belongs to another user or a system process."
    }

    // MARK: restarts

    /// Watches the port after a stop and reports what takes it. Uses lsof only: a test bind could get in the
    /// way of the very server that is starting.
    public func watchForRetake(_ plan: StopPlan, seconds: TimeInterval = 5) throws -> Retake? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let r = try retake(plan) { return r }
            usleep(400_000)
        } while Date() < end
        return try retake(plan)
    }

    private func retake(_ plan: StopPlan) throws -> Retake? {
        let port = plan.listener.port, mine = Set(plan.targets.map(\.identity))
        guard try !scanner.sockets(port: port).isEmpty else { return nil }
        let new = try scanner.scan(port: port).filter { !mine.contains($0.process.identity) && !plan.neighbours.contains($0.process.identity) }
        guard !new.isEmpty else { return nil }
        let old = Set(Self.ownParents(plan.ancestors).map(\.identity))
        let common = new.lazy.flatMap { ProcessReader.ancestors(of: $0.pid) }.first { old.contains($0.identity) }
        return Retake(listeners: new, watcher: common.flatMap(Self.makeWatcher))
    }

    /// Parents up to, but not including, the session or shell the user works in.
    static func ownParents(_ chain: [ProcessSummary]) -> [ProcessSummary] { Array(chain.prefix { refusal($0) == nil }) }

    static func isKnownWatcher(_ p: ProcessSummary) -> Bool {
        let names: Set<String> = ["nodemon", "nodemon.js", "ts-node-dev", "tsnd", "watchexec", "cargo-watch", "entr", "air", "reflex", "pm2"]
        let words = p.args.map { ($0 as NSString).lastPathComponent }
        return words.prefix(3).contains(where: names.contains) || names.contains(p.name)
            || Watcher.option(p.args) != nil
            || (words.contains("tsx") && words.contains("watch")) || p.command.hasPrefix("PM2 ")
    }

    private func runningWatcher(_ ancestors: [ProcessSummary]) -> Watcher? {
        Self.ownParents(ancestors).first { Self.isKnownWatcher($0) && ProcessReader.isAlive($0.identity) }.flatMap(Self.makeWatcher)
    }

    static func makeWatcher(_ p: ProcessSummary) -> Watcher? {
        let all = [p] + ProcessReader.descendants(of: p.pid)
        // Never offer to stop something that has a session or a database below it.
        guard all.allSatisfy({ refusal($0) == nil && Classifier.databases[$0.name] == nil }) else { return nil }
        return Watcher(process: p, willStop: all)
    }

    /// Stops something PortCaptain started earlier, with everything below it.
    public func stopLeftover(_ id: ProcessIdentity, port: Int) throws {
        guard let p = ProcessReader.summary(id.pid), p.identity == id else { return }
        guard let w = Self.makeWatcher(p) else { throw StopError.refused("\(p.name) (PID \(p.pid)) can't be stopped from here.") }
        _ = try stopWatcher(w, port: port)
    }

    /// Stops the server together with its watcher, if it has one. Used when many servers are stopped at once.
    public func stopWithWatcher(_ plan: StopPlan) throws -> StopOutcome {
        guard let w = plan.watcher, ProcessReader.isAlive(w.process.identity) else { return try stopOrGone(plan) }
        let result: StopOutcome
        do { result = try stopWatcher(w, port: plan.listener.port) }
        catch StopError.changed { return try stopOrGone(plan) } // ended just now, for example a watcher shared by two servers
        guard case .retaken(let r) = result else { return result }
        let holders = Set(r.listeners.map(\.process.identity))
        if plan.targets.contains(where: { holders.contains($0.identity) }) { return .stillRunning }
        return holders.isSubset(of: plan.neighbours) ? .othersRemain(r.listeners) : result
    }

    /// A normal stop, which also succeeds if the server is already gone and its port is free.
    private func stopOrGone(_ plan: StopPlan) throws -> StopOutcome {
        do { return try stop(plan) }
        catch StopError.changed(let m) {
            let port = plan.listener.port
            guard !ProcessReader.isAlive(plan.listener.process.identity), try scanner.sockets(port: port).isEmpty,
                  PortProbe.test(port) == .free else { throw StopError.changed(m) }
            return .stopped(idleWatcher: nil)
        }
    }

    /// Stops the watcher and then whatever is left of the processes that were shown to the user, and nothing else.
    public func stopWatcher(_ w: Watcher, port: Int) throws -> StopOutcome {
        guard ProcessReader.isAlive(w.process.identity) else { throw StopError.changed("\(w.process.name) (PID \(w.process.pid)) has already ended.") }
        for p in w.willStop { if let why = Self.refusal(p) { throw StopError.refused(why) } }
        try signal(w.process, SIGTERM)
        let start = Date()
        var signalled = false
        while Date().timeIntervalSince(start) < 4 {
            let left = w.willStop.filter { ProcessReader.isAlive($0.identity) }
            if left.isEmpty { break }
            if !signalled, Date().timeIntervalSince(start) > 1 { signalled = true; for p in left { try signal(p, SIGTERM) } }
            usleep(100_000)
        }
        let now = try scanner.scan(port: port)
        if now.isEmpty {
            guard PortProbe.test(port) != .inUse else { throw StopError.failed(Self.hiddenOwner(port)) }
            return w.willStop.contains { ProcessReader.isAlive($0.identity) } ? .portFreeProcessAlive : .stopped(idleWatcher: nil)
        }
        return .retaken(Retake(listeners: now, watcher: nil))
    }
}
