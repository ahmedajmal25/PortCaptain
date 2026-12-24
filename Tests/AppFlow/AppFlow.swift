import AppKit
import PortCore

/// Runs the app's model (the code behind its buttons) against servers started here: `make app-test`
@main @MainActor struct AppFlow {
    static func main() async throws {
        // Small files in the system temp folder; macOS cleans that folder itself.
        let dir = NSTemporaryDirectory() + "portcaptain-flow-\(UUID())"
        var servers: [Process] = []
        func stopLeftovers() { servers.forEach { if $0.isRunning { kill($0.processIdentifier, SIGKILL) } } }
        var ports: [Int] = [], next = 48_200
        while ports.count < 10 { let p = PortProbe.nextFree(from: next, occupied: [])!; ports.append(p); next = p + 1 }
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

        let hidden = UUID().uuidString
        // Like a real project: a shell line with a setting typed in it, then npm, then the server
        func command(_ line: String, in d: String) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", line]; p.currentDirectoryURL = URL(fileURLWithPath: d)
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            p.environment = ProcessInfo.processInfo.environment.merging(["FLOW_HIDDEN": hidden]) { $1 }
            try p.run(); servers.append(p)
        }
        let echo = "require('http').createServer((q,r)=>r.end([process.env.FLOW_MARK,process.env.FLOW_HIDDEN,process.argv[3],process.cwd()].join('|'))).listen(+process.argv[2],'127.0.0.1')"
        for name in ["flow-npm", "flow-two"] {
            try FileManager.default.createDirectory(atPath: dir + "/" + name, withIntermediateDirectories: true)
            try #"{"name":"\#(name)","scripts":{"dev":"node s.js \#(ports[6]) 'a b'"}}"#.write(toFile: dir + "/\(name)/package.json", atomically: true, encoding: .utf8)
            try echo.write(toFile: dir + "/\(name)/s.js", atomically: true, encoding: .utf8)
        }
        try command("cd ../flow-npm && FLOW_MARK='secret value' npm run dev", in: dir + "/flow-two")
        try command("node s.js \(ports[7]) x & node s.js \(ports[8]) y & wait", in: dir + "/flow-two")
        // Outlives its server without any sign of being a watcher
        try FileManager.default.createDirectory(atPath: dir + "/flow-left", withIntermediateDirectories: true)
        try #"{"name":"flow-left"}"#.write(toFile: dir + "/flow-left/package.json", atomically: true, encoding: .utf8)
        try echo.write(toFile: dir + "/flow-left/s.js", atomically: true, encoding: .utf8)
        try "require('child_process').spawn(process.execPath,['s.js',process.argv[2],'z']);setInterval(()=>{},1e3)".write(toFile: dir + "/flow-left/keep.js", atomically: true, encoding: .utf8)
        try command("exec node keep.js \(ports[9])", in: dir + "/flow-left")
        let keeper = servers.last!
        func body(_ port: Int) async -> String? {
            guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)")!) else { return nil }
            return String(decoding: d, as: UTF8.self)
        }

        // Not the user's own groups
        let m = AppModel(groupStore: GroupStore(file: URL(fileURLWithPath: dir + "/groups.json")))
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "  card: \(String(describing: m.card))"))
            if !ok { failed = true }
        }
        func finish() -> Never {
            for p in ports[6...] { if let r = m.rows.first(where: { $0.port == p }), r.folder?.contains("/portcaptain-flow-") == true {
                // Started again by the app: it has its own session, so its parent ends with it.
                if getsid(r.pid) != getsid(0), getpgid(r.pid) == getsid(r.pid) { kill(-getpgid(r.pid), SIGKILL) } else { kill(r.pid, SIGKILL) }
            } }
            stopLeftovers(); exit(failed ? 1 : 0)
        }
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

        // Kill, then start again
        let before = await body(ports[6])
        check("test server has its setting", before?.hasPrefix("secret value|\(hidden)|a b|") == true)
        m.askStop(row(ports[6])!)
        _ = await until { m.card != nil }
        guard case .confirm(let np)? = m.card else { check("Kill asks first (npm)", false); finish() }
        check("the environment never shows up in printed values", np.launch != nil && ![String(describing: np), String(reflecting: np)].contains { $0.contains(hidden) })
        m.stop(np, .term)
        let gone = await until { m.recentlyStopped.map(\.listener.port) == [ports[6]] }
        check("a killed server appears in Recently stopped", gone && PortProbe.test(ports[6]) == .free)
        guard gone else { finish() }
        m.startAgain(m.recentlyStopped)
        let again = await until(20) { if case .success(let s) = m.card { return s.contains("running again") }; return false }
        let after = await body(ports[6])
        check("Start again restores command, folder and setting", again && after == before && m.recentlyStopped.isEmpty)
        let first = row(ports[6])
        check("it keeps running without this app", first.map { getsid($0.pid) != getsid(0) && getsid($0.pid) > 0 } == true)

        m.card = nil; if let first { m.askRestart(first) }
        _ = await until { m.card != nil }
        guard case .confirmRestart(let rp)? = m.card else { check("Restart asks first", false); finish() }
        check("Restart asks first", row(ports[6])?.pid == first?.pid)
        m.restart(rp)
        let restarted = await until(20) { if case .success(let s) = m.card { return s.contains("running again") }; return false }
        let third = await body(ports[6])
        check("Restart replaces the process, same server", restarted && third == before && row(ports[6])?.pid != first?.pid)

        // Two servers under one parent: starting one again must not start a second copy of the other.
        let sibling = row(ports[8])?.process.identity
        m.card = nil; m.askRestart(row(ports[7])!)
        _ = await until { m.card != nil }
        if case .confirmRestart(let tp)? = m.card { m.restart(tp) }
        let two = await until(20) { if case .success(let s) = m.card { return s.contains("running again") }; return false }
        check("Restart leaves the neighbour alone", two && sibling != nil && row(ports[8])?.process.identity == sibling && m.rows.filter { $0.port == ports[8] }.count == 1)

        // A port taken by someone else is left alone.
        m.startAgain([Stopped(listener: rp.listener, launch: rp.launch!)])
        let refused = await until(10) { if case .problem(let s) = m.card { return s.contains("used by something else") }; return false }
        let still = await body(ports[6])
        check("Start again refuses a port in use", refused && still == before)
        m.card = nil

        // Part of the old command still runs: ask, then replace it.
        m.askStop(row(ports[9])!)
        _ = await until { m.card != nil }
        guard case .confirm(let lp)? = m.card else { check("Kill asks first (leftover)", false); finish() }
        m.stop(lp, .term)
        _ = await until { m.recentlyStopped.contains { $0.listener.port == ports[9] } }
        m.startAgain(m.recentlyStopped.filter { $0.listener.port == ports[9] })
        let asked = await until(12) { if case .leftovers = m.card { return true }; return false }
        guard case .leftovers(let left, _)? = m.card else { check("Start again asks about a leftover", false); finish() }
        check("Start again asks about a leftover and stops nothing yet", asked && left.flatMap(\.process.willStop).map(\.pid) == [keeper.processIdentifier] && keeper.isRunning)
        m.startAgain(stopping: left)
        let replaced = await until(20) { if case .success(let s) = m.card { return s.contains("running again") }; return false }
        let leftBody = await body(ports[9])
        check("the leftover is replaced by one new copy", replaced && !keeper.isRunning && leftBody?.contains("|\(hidden)|z|") == true && m.rows.filter { $0.port == ports[9] }.count == 1)
        m.card = nil

        m.askStop(m.listed.first { $0.listeners.contains { $0.port == ports[0] } }!)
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
        check("Start again would run nodemon, not just the server", m.recentlyStopped.first { $0.listener.port == ports[5] }?.launch.command.contains("/nodemon") == true)
        check("the other nodemon still runs", nodemon.isRunning)

        // Kill all, limited to the servers started here: the user's own servers must never be part of a test.
        let mine = m.devServers.filter { ports[..<6].contains($0.port) }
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
