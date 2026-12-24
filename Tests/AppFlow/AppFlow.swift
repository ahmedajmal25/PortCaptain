import AppKit
import PortCore

/// Runs the app's model (the code behind its buttons) against servers started here: `make app-test`
@main @MainActor struct AppFlow {
    static func main() async throws {
        // Small files in the system temp folder; macOS cleans that folder itself.
        let dir = NSTemporaryDirectory() + "portpilot-flow-\(UUID())"
        var servers: [Process] = []
        func stopLeftovers() { servers.forEach { if $0.isRunning { kill($0.processIdentifier, SIGKILL) } } }
        var ports: [Int] = [], next = 48_200
        while ports.count < 6 { let p = PortProbe.nextFree(from: next, occupied: [])!; ports.append(p); next = p + 1 }
        func start(_ project: String, _ port: Int, ignoreTerm: Bool = false) throws {
            let d = dir + "/" + project
            try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
            try #"{"name":"\#(project)"}"#.write(toFile: d + "/package.json", atomically: true, encoding: .utf8)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-c", (ignoreTerm ? "import signal; signal.signal(signal.SIGTERM, signal.SIG_IGN)\n" : "")
                + "import http.server as h; h.HTTPServer(('127.0.0.1',\(port)),h.SimpleHTTPRequestHandler).serve_forever()"]
            p.currentDirectoryURL = URL(fileURLWithPath: d)
            try p.run(); servers.append(p)
        }
        try start("flow-pair", ports[0]); try start("flow-pair", ports[1])
        try start("flow-other", ports[2]); try start("flow-stubborn", ports[3], ignoreTerm: true)

        // A server under a stand-in nodemon
        func startNodemon(_ project: String, _ port: Int) throws -> Process {
        let nmDir = dir + "/" + project, bin = nmDir + "/node_modules/.bin"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try #"{"name":"\#(project)"}"#.write(toFile: nmDir + "/package.json", atomically: true, encoding: .utf8)
        try "require('http').createServer((q,r)=>r.end('x')).listen(+process.argv[2],'127.0.0.1')".write(toFile: nmDir + "/s.js", atomically: true, encoding: .utf8)
        // Restarts its server at once, so killing only the server would not be enough.
        try "const g=()=>require('child_process').spawn(process.execPath,['s.js',process.argv[2]]).on('exit',g);g()".write(toFile: bin + "/nodemon", atomically: true, encoding: .utf8)
        let nodemon = Process()
        nodemon.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/node"); nodemon.arguments = [bin + "/nodemon", String(port)]
        nodemon.currentDirectoryURL = URL(fileURLWithPath: nmDir)
        try nodemon.run(); servers.append(nodemon)
        return nodemon
        }
        let nodemon = try startNodemon("flow-nm", ports[4]), single = try startNodemon("flow-single", ports[5])

        let m = AppModel()
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "  card: \(String(describing: m.card))"))
            if !ok { failed = true }
        }
        func finish() -> Never { stopLeftovers(); exit(failed ? 1 : 0) }
        func until(_ seconds: Double = 8, _ done: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) { if done() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return done()
        }
        func row(_ p: Int) -> Listener? { m.rows.first { $0.port == p } }

        m.setVisible(true)
        let all = await until { ports.allSatisfy { row($0) != nil } }
        check("list refreshes by itself while open", all)
        guard all else { finish() }

        m.search = String(ports[0]); check("search by port", m.visibleRows.map(\.port) == [ports[0]])
        m.search = "flow-other"; check("search by project", m.visibleRows.map(\.port) == [ports[2]])
        m.search = ""

        m.askStop(m.groups.first { $0.listeners.contains { $0.port == ports[0] } }!)
        _ = await until { m.card != nil }
        guard case .confirmGroup(_, let name, let plans)? = m.card else { check("Stop project lists its servers", false); finish() }
        check("Stop project lists exactly its two servers", Set(plans.map(\.listener.port)) == Set(ports[0...1]) && servers[0].isRunning)
        m.stopAll(plans, name: name)
        _ = await until { if case .success = m.card { return true }; return false }
        check("Stop project stops both", !servers[0].isRunning && !servers[1].isRunning)
        check("the other project still runs", servers[2].isRunning && row(ports[2]) != nil)

        m.search = String(ports[0])
        let free = await until { m.answer == .free(ports[0]) }
        check("typed port says it is free", free)
        m.search = ""

        m.card = nil; m.askStop(row(ports[3])!)
        _ = await until { m.card != nil }
        guard case .confirm(let plan)? = m.card else { check("Kill asks first", false); finish() }
        m.stop(plan, .term)
        let offered = await until { if case .force = m.card { return true }; return false }
        check("Force Kill is offered when SIGTERM is ignored", offered && servers[3].isRunning)
        m.stop(plan, .force)
        let forced = await until { if case .success = m.card { return true }; return false }
        check("Force Kill frees the port", forced && !servers[3].isRunning)

        m.card = nil; m.askStop(row(ports[5])!)
        _ = await until { m.card != nil }
        guard case .confirm(let one)? = m.card, one.watcher?.name == "nodemon" else { check("Kill question includes nodemon", false); finish() }
        check("Kill question includes nodemon", m.includeWatchers && single.isRunning)
        m.stop(one, .withWatcher)
        let both = await until(12) { if case .success(let s) = m.card { return s.contains("and nodemon") }; return false }
        try? await Task.sleep(for: .seconds(1))
        check("one Kill stops the server and nodemon", both && !single.isRunning && PortProbe.test(ports[5]) == .free)
        check("the other nodemon still runs", nodemon.isRunning)

        // Kill all, limited to the servers started here: the user's own servers must never be part of a test.
        let mine = m.devServers.filter { ports.contains($0.port) }
        m.card = nil; m.askKillAll(mine)
        _ = await until { m.card != nil }
        guard case .confirmGroup(_, let allName, let allPlans)? = m.card, Set(allPlans.map(\.listener.port)) == [ports[2], ports[4]] else { check("Kill all lists its servers", false); finish() }
        check("Kill all lists the servers and the watcher, nothing stopped yet", allPlans.compactMap(\.watcher).map(\.name) == ["nodemon"] && servers[2].isRunning && nodemon.isRunning)
        m.stopAll(allPlans, name: allName)
        let done = await until(12) { if case .success = m.card { return true }; return false }
        check("Kill all stops the servers and the watcher", done && !servers[2].isRunning && !nodemon.isRunning)
        try? await Task.sleep(for: .seconds(1.5))
        check("their ports stay free", PortProbe.test(ports[2]) == .free && PortProbe.test(ports[4]) == .free)
        finish()
    }
}
