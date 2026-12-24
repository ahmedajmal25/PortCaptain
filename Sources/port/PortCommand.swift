import Foundation
import PortCore

enum Exit: Int32 { case ok = 0, failed = 1, usage = 2, portFree = 3, ownerHidden = 4, refused = 5, cancelled = 6, stillRunning = 7, retaken = 8 }

let help = """
port: see and stop what runs on your ports

  port list [--all] [--json]   dev servers and their projects (--all adds system processes and apps)
  port 3000 [--json]           what is on port 3000
  port free 3000 [--json]      nearest free port, starting at 3000
  port kill 3000               show the project, ask, then stop it

Exit codes
  0 done      1 error     2 wrong usage     3 port is free, nothing to show or stop
  4 port in use, owner not visible          5 refused (protected, changed, or no terminal)
  6 cancelled 7 still running               8 port was taken again after the stop
"""

func quit(_ code: Exit, _ message: String? = nil) -> Never {
    if let message { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    exit(code.rawValue)
}
func show(_ s: String) { print(Format.clean(s)); fflush(stdout) }
func printJSON<T: Encodable>(_ v: T) {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    print(String(decoding: try! e.encode(v), as: UTF8.self))
}
func parsePort(_ s: String) -> Int {
    guard let p = Int(s), (1...65535).contains(p) else { quit(.usage, "\"\(Format.clean(s))\" is not a port. Use a number from 1 to 65535.") }
    return p
}
func ask(_ question: String) -> String {
    FileHandle.standardOutput.write(Data((question + " ").utf8))
    return (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
}
func confirmed(_ question: String) -> Bool { ["y", "yes"].contains(ask(question + " [y/N]")) }

func details(_ l: Listener) {
    var head = "\(l.port)  \(l.title)"
    if l.networkReachable { head += "  [reachable from your network]" }
    if l.isLongRunning { head += "  [running over 12 hours]" }
    show(head)
    func row(_ k: String, _ v: String?) { if let v { show("  " + k.padding(toLength: 12, withPad: " ", startingAt: 0) + v) } }
    row("Process", "\(l.process.name), PID \(l.pid)" + (l.workers.isEmpty ? "" : ", \(l.workers.count) worker(s)"))
    if let label = l.label { row("Type", label) }
    if let c = l.container { row("Container", "\(c.name) (\(c.image))") }
    if let s = l.brewService { row("Service", "Homebrew service \"\(s)\"") }
    row("Folder", (l.project?.folder ?? l.folder).map(Format.path))
    row("Branch", l.project?.branch)
    row("Started", "\(Format.start(l.startDate)), up \(Format.uptime(since: l.startDate))")
    if l.kind.isMine { row("Started by", l.origin.label) }
    row("Memory/CPU", "\(Format.memory(l.memory)), \(Format.cpu(l.cpuPercent))")
    row("Listens on", l.addresses.joined(separator: ", "))
    row("Command", l.process.command)
    row("Note", l.note)
    if l.conflict { row("Warning", "Another process also listens on port \(l.port). Which one answers depends on IPv4 or IPv6.") }
    if !l.canStop { row("Info", l.whyNotStoppable) }
}

func table(_ rows: [Listener]) {
    var lines = [["PORT", "PROJECT", "PROCESS", "PID", "UP", "STARTED", "STARTED BY", "BRANCH", "FOLDER"]]
    for l in rows {
        lines.append([String(l.port), l.shortTitle, l.process.name, String(l.pid), Format.uptime(since: l.startDate), Format.start(l.startDate),
                      l.kind.isMine ? l.origin.label : l.kind == .session ? "session" : "system/app", l.project?.branch ?? "-",
                      (l.project?.folder ?? l.folder).map(Format.path) ?? "-"].map(Format.clean))
    }
    let widths = lines[0].indices.map { c in lines.map { $0[c].count }.max()! }
    for line in lines {
        print(line.enumerated().map { i, s in i == line.count - 1 ? s : s + String(repeating: " ", count: widths[i] - s.count) }.joined(separator: "  "))
    }
    for l in rows {
        if l.networkReachable, l.kind.isMine { show("! \(l.port) is reachable from your network") }
        if l.isLongRunning { show("! \(l.port) has been running for \(Format.uptime(since: l.startDate))") }
        if l.conflict { show("! \(l.port) is used by more than one process (PID \(l.pid))") }
        if let n = l.note { show("! \(l.port): \(n)") }
    }
}

struct Lookup: Encodable { let port: Int; let status: String; let message: String?; let listeners: [ListenerReport] }

func lookup(_ port: Int, json: Bool, scanner: PortScanner) throws -> Never {
    let rows = try scanner.scan(port: port, sampleCPU: true)
    let state = rows.isEmpty ? PortProbe.test(port) : .inUse
    let status: String, message: String?, code: Exit
    switch state {
    case .inUse where rows.isEmpty: (status, message, code) = ("in_use_owner_hidden", Stopper.hiddenOwner(port), .ownerHidden)
    case .inUse: (status, message, code) = ("in_use", nil, .ok)
    case .free: (status, message, code) = ("free", "\(port) is free", .portFree)
    case .unknown(let why): (status, message, code) = ("unknown", "No visible process uses \(port), but it could not be tested: \(why).", .ownerHidden)
    }
    if json { printJSON(Lookup(port: port, status: status, message: message, listeners: rows.map(ListenerReport.init))) }
    else if let message { show(message) }
    else { for (i, l) in rows.enumerated() { if i > 0 { print("") }; details(l) } }
    exit(code.rawValue)
}

func report(_ o: StopOutcome, plan: StopPlan, stopper: Stopper) throws -> Never {
    let port = plan.listener.port
    switch o {
    case .stillRunning:
        show("PID \(plan.listener.pid) is still running after 3 seconds.")
        if plan.listener.kind == .database { show("Force killing a database can lose recent data.") }
        guard confirmed("Force kill it?") else { quit(.stillRunning, "Not killed. Port \(port) is still in use.") }
        let forced = try stopper.stop(plan, force: true)
        if case .stillRunning = forced { quit(.stillRunning, "It could not be killed. Port \(port) is still in use.") }
        try report(forced, plan: plan, stopper: stopper)
    case .othersRemain(let rows):
        show("Stopped \(plan.listener.title), but port \(port) is still used by:")
        rows.forEach(details)
        exit(Exit.retaken.rawValue)
    case .retaken(let r):
        show("Port \(port) was taken again by:")
        r.listeners.forEach(details)
        guard let w = r.watcher else { exit(Exit.retaken.rawValue) }
        show("It was restarted by \(w.name) (PID \(w.process.pid)).")
        try offer(w, port: port, stopper: stopper, declined: .retaken)
    case .portFreeProcessAlive:
        show("Port \(port) is free. PID \(plan.listener.pid) is still finishing its work.")
        exit(0)
    case .stopped(let idle):
        show("Stopped \(plan.listener.title). Port \(port) is free. Checking 5 seconds for a restart...")
        if let r = try stopper.watchForRetake(plan) { try report(.retaken(r), plan: plan, stopper: stopper) }
        guard let w = idle, ProcessReader.isAlive(w.process.identity) else { show("Done, port \(port) is still free."); exit(0) }
        show("Port \(port) is still free, but the watcher \(w.name) (PID \(w.process.pid)) is running and may start the server again.")
        try offer(w, port: port, stopper: stopper, declined: .ok)
    }
}

func offer(_ w: Watcher, port: Int, stopper: Stopper, declined: Exit) throws -> Never {
    show("Stopping the watcher will stop exactly these processes:")
    for p in w.willStop { show("  PID \(p.pid)  \(p.command)") }
    guard confirmed("Stop \(Format.clean(w.name)) too?") else { exit(declined.rawValue) }
    switch try stopper.stopWatcher(w, port: port) {
    case .stopped, .portFreeProcessAlive: show("\(w.name) stopped. Port \(port) is free."); exit(0)
    case .retaken(let r): show("Port \(port) is still in use:"); r.listeners.forEach(details); exit(Exit.retaken.rawValue)
    default: quit(.stillRunning, "Port \(port) is still in use.")
    }
}

func killPort(_ port: Int, scanner: PortScanner) throws -> Never {
    guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
        quit(.refused, "Refused: \"port kill\" needs a person to confirm in an interactive terminal. Nothing was stopped. Ask the user to run: port kill \(port)")
    }
    let rows = try scanner.scan(port: port, sampleCPU: true)
    guard !rows.isEmpty else { try lookup(port, json: false, scanner: scanner) }
    for (i, l) in rows.enumerated() { if i > 0 { print("") }; details(l) }
    print("")
    var target = rows[0]
    if rows.count > 1 {
        let answer = ask("Several processes use port \(port). Type the PID to stop, or press Return to cancel:")
        guard let l = rows.first(where: { String($0.pid) == answer }) else { quit(.cancelled, "Cancelled. Nothing was stopped.") }
        target = l
    }
    guard target.canStop else { quit(.refused, "Refused. " + (target.whyNotStoppable ?? "")) }
    let stopper = Stopper(scanner: scanner)
    let plan = try stopper.plan(target)
    if !plan.otherPorts.isEmpty { show("This also closes port(s) \(plan.otherPorts.map(String.init).joined(separator: ", ")), used by the same process.") }

    if target.kind == .docker, let c = target.container {
        guard confirmed("Stop container \(Format.clean(c.name))?") else { quit(.cancelled, "Cancelled. Nothing was stopped.") }
        try report(try stopper.stopContainer(plan), plan: plan, stopper: stopper)
    }
    guard confirmed("Stop \(Format.clean(target.title)) (PID \(target.pid)) on port \(port)?") else { quit(.cancelled, "Cancelled. Nothing was stopped.") }
    if target.kind == .database {
        let name = target.label ?? "database"
        guard ask("\(name) is a database and other projects may use it. Type \"\(name.lowercased())\" to confirm:") == name.lowercased() else {
            quit(.cancelled, "Cancelled. Nothing was stopped.")
        }
        if let s = target.brewService {
            show("Homebrew runs it as a service and would start it again after a kill.")
            guard confirmed("Run \"brew services stop \(s)\" instead? It also won't start at login until you start it again.") else { quit(.cancelled, "Cancelled. Nothing was stopped.") }
            try report(try stopper.stopBrewService(plan), plan: plan, stopper: stopper)
        }
    }
    try report(try stopper.stop(plan), plan: plan, stopper: stopper)
}

@main struct PortCommand {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        func flag(_ f: String) -> Bool { let had = args.contains(f); args.removeAll { $0 == f }; return had }
        if args.isEmpty { print(help); exit(Exit.usage.rawValue) }
        if flag("--help") || flag("-h") || args == ["help"] { print(help); exit(0) }
        let json = flag("--json"), all = flag("--all")
        if let bad = args.first(where: { $0.hasPrefix("-") }) { quit(.usage, "Unknown option \(Format.clean(bad)).\n\n\(help)") }
        if all, args != ["list"] { quit(.usage, "--all only works with \"port list\".") }
        let scanner = PortScanner()
        do {
            switch (args.first, args.count) {
            case ("list", 1):
                let rows = try scanner.scan(sampleCPU: json).filter { all || $0.kind.isMine }
                if json { printJSON(rows.map(ListenerReport.init)) }
                else if rows.isEmpty { print("No dev servers are running.") }
                else { table(rows) }
            case ("free", 2):
                let start = parsePort(args[1])
                guard let p = PortProbe.nextFree(from: start, occupied: Set(try scanner.sockets().map(\.port))) else {
                    quit(.failed, "No free port found from \(start) up.")
                }
                if json { printJSON(["requested": start, "port": p]) } else { print(p) }
            case ("kill", 2):
                let p = parsePort(args[1])
                if json { quit(.usage, "\"port kill\" has no --json, because it asks for confirmation.") }
                try killPort(p, scanner: scanner)
            case (let s?, 1) where Int(s) != nil: try lookup(parsePort(s), json: json, scanner: scanner)
            default: quit(.usage, "Unknown command.\n\n\(help)")
            }
        } catch let e as StopError {
            if case .failed(let m) = e { quit(.failed, m) }
            quit(.refused, e.localizedDescription)
        } catch { quit(.failed, error.localizedDescription) }
    }
}
