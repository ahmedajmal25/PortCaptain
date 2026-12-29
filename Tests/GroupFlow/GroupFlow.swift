import AppKit
import PortCore

/// Makes, starts, switches and stops groups the way the window does: `make group-test`
/// Another first port can be given, to run it several times at once.
/// Every group here holds only projects made here, in a temp folder on unused ports.
@main @MainActor struct GroupFlow {
    static func main() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path.replacingOccurrences(of: "/var/", with: "/private/var/").replacingOccurrences(of: "/private/private", with: "/private") + "/portcaptain-groups-\(UUID())"
        let fm = FileManager.default
        var ports: [Int] = [], next = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 48_400
        while ports.count < 9 { let p = PortProbe.nextFree(from: next, occupied: [])!; ports.append(p); next = p + 1 }
        let web = ports[0], gardenApi = ports[1], kitchenApi = ports[2], photos = ports[3], demo = ports[4], outside = ports[5], silent = ports[6], wrong = ports[7], other = ports[8]

        let server = "require('http').createServer((q,r)=>r.end([process.cwd().split('/').pop(),process.env.MARK].join('|'))).listen(+(process.env.LISTEN||process.env.PORT),'127.0.0.1')"
        func project(_ name: String, _ port: Int, _ script: String = "node s.js") throws {
            let d = dir + "/projects/" + name
            try fm.createDirectory(atPath: d + "/node_modules/.bin", withIntermediateDirectories: true)
            for (f, t) in [("package.json", #"{"name":"\#(name)","scripts":{"dev":"\#(script)"}}"#), (".env", "PORT=\(port)\n"), ("s.js", server),
                           // Restarts its server at once, like a watcher
                           ("node_modules/.bin/nodemon", "#!/usr/bin/env node\nconst g=()=>require('child_process').spawn(process.execPath,['s.js']).on('exit',g);g()")] {
                try t.write(toFile: d + "/" + f, atomically: true, encoding: .utf8)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d + "/node_modules/.bin/nodemon")
        }
        try project("garden-web", web); try project("garden-api", gardenApi, "nodemon s.js"); try project("kitchen-web", web); try project("kitchen-api", kitchenApi)
        try project("photos", photos); try project("demo", demo, "node --env-file=.env s.js")
        try "PORT=\(demo)\nMARK=old\n".write(toFile: dir + "/projects/demo/.env", atomically: true, encoding: .utf8)
        try project("silent", silent, "node -e 'setInterval(()=>{},1e3)'"); try project("wrong", wrong, "LISTEN=\(other) node s.js"); try project("broken", gardenApi, "node missing.js")
        try project("outsider", outside)

        let suite = "portcaptain-group-test-\(getpid())", defaults = UserDefaults(suiteName: suite)!
        defaults.set(dir + "/projects", forKey: "projectsFolder")
        let store = GroupStore(file: URL(fileURLWithPath: dir + "/groups.json")), m = AppModel(groupStore: store, defaults: defaults)

        let out = Process()
        out.executableURL = URL(fileURLWithPath: "/usr/bin/env"); out.arguments = ["node", "s.js"]; out.currentDirectoryURL = URL(fileURLWithPath: dir + "/projects/outsider")
        out.environment = ProcessInfo.processInfo.environment.merging(["PORT": String(outside)]) { $1 }
        try out.run()

        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "\n      card: \(String(describing: m.card).prefix(900))\n      draft: \(m.draft?.error ?? "-")")); fflush(stdout)
            if !ok { failed = true }
        }
        func finish() -> Never {
            // Only what runs from this test's own folder and was started for it
            let mine = m.rows.filter { $0.folder?.hasPrefix(dir) == true }.map(\.pid) + m.launched.values.filter(ProcessReader.isAlive).map(\.pid)
            for p in mine where getsid(p) != getsid(0) && getsid(p) > 1 { kill(-getsid(p), SIGKILL) }
            if out.isRunning { out.terminate() }
            defaults.removePersistentDomain(forName: suite)
            print(failed ? "FAILED" : "All group tests passed"); exit(failed ? 1 : 0)
        }
        func until(_ seconds: Double = 10, _ done: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 20) { if done() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        func settled() async { _ = await until(40) { if case .progress = m.card { return false }; return !m.busy }; await m.refresh() }
        func success() -> String? { if case .success(let s)? = m.card { return s }; return nil }
        func body(_ port: Int) async -> String? {
            guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)")!) else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        func pid(_ port: Int) -> ProcessIdentity? { m.rows.first { $0.port == port }?.process.identity }
        func group(_ n: String) -> ServerGroup { m.serverGroups.first { $0.name == n }! }
        func make(_ name: String, _ projects: [String], _ change: (inout GroupDraft) -> Void = { _ in }) async -> Bool {
            m.newGroup()
            guard await until(10, { m.draft?.projects.count == 10 }) else { return false }
            for p in projects { m.toggle(m.draft!.projects.first { $0.folderName == p }!) }
            m.draft!.name = name; change(&m.draft!); m.saveDraft()
            return m.draft == nil
        }

        // Making groups
        m.setVisible(true)
        _ = await until { pid(outside) != nil }
        let madeGarden = await make("Garden", ["garden-web", "garden-api", "photos"]) { d in d.servers[0].settings = "MARK='a b'" }
        check("a group is made from ticked projects", madeGarden)
        guard madeGarden else { finish() }
        check("ports come from the projects", group("Garden").servers.map(\.port) == [web, gardenApi, photos].sorted() && group("Garden").servers.allSatisfy { $0.command == "npm run dev" })
        let noName = await make("", ["demo"]); check("a name is required", !noName && m.draft?.error != nil)
        let twice = await make("garden", ["demo"]); check("a name can't be used twice", !twice && m.draft?.error?.contains("already") == true)
        let same = await make("Both", ["garden-web", "kitchen-web"]); check("one port twice in a group is refused", !same && m.draft?.error?.contains("already uses port") == true)
        let shell = await make("Shell", ["demo"]) { $0.servers[0].command = "npm run dev && echo hi" }; check("shell operators are refused", !shell && m.draft?.error?.contains("script") == true)
        m.draft = nil
        let madeKitchen = await make("Kitchen", ["kitchen-web", "kitchen-api", "photos"]), madeDemo = await make("Demo", ["demo"])
        check("more groups are made and saved", madeKitchen && madeDemo && (try? store.load()) == m.serverGroups && m.serverGroups.count == 3)
        guard madeKitchen, madeDemo else { finish() }
        check("nothing runs yet", m.serverGroups.allSatisfy { m.state($0) == .stopped })

        // Starting
        m.start(group("Garden")); check("a second start is blocked while one runs", m.busy); await settled()
        check("Start runs the whole group", success()?.hasPrefix("Garden is running") == true && m.state(group("Garden")) == .running)
        guard success() != nil else { finish() }
        let gardenBody = await body(web); check("the setting and the port are passed on", gardenBody == "garden-web|a b")
        check("servers don't depend on this app", pid(web).map { getsid($0.pid) != getsid(0) } == true)
        check("the other group only shares a server", m.state(group("Kitchen")) == .stopped && m.detail(group("Kitchen")).contains("1 shared with Garden"))
        m.start(group("Demo")); await settled()
        check("Start leaves other groups alone", m.state(group("Garden")) == .running && m.state(group("Demo")) == .running)

        // Switching with two groups running
        let photosBefore = pid(photos), outsideBefore = pid(outside)
        m.card = nil; m.askSwitch(to: group("Kitchen"))
        _ = await until { m.card != nil }
        guard case .group(let change)? = m.card else { check("Switch asks first", false); finish() }
        check("Switch lists what stops", Set(change.stops.map(\.server.port)) == [web, gardenApi, demo] && Set(change.stops.map(\.from)) == ["Garden", "Demo"])
        check("Switch lists what starts and what stays", Set(change.starts?.map(\.port) ?? []) == [web, kitchenApi] && change.kept.map(\.port) == [photos] && change.blocked.isEmpty)
        check("nothing stopped yet", m.state(group("Garden")) == .running && m.state(group("Demo")) == .running)
        m.run(change); await settled()
        let kitchenBody = await body(web)
        check("Switch replaces the server on the same port", success()?.hasPrefix("Kitchen is running") == true && kitchenBody?.hasPrefix("kitchen-web|") == true)
        check("both other groups are stopped, their watcher too", m.state(group("Garden")) == .stopped && m.state(group("Demo")) == .stopped && PortProbe.test(gardenApi) == .free && PortProbe.test(demo) == .free)
        check("the shared server was never restarted", photosBefore != nil && pid(photos) == photosBefore)
        check("a server in no group was never touched", outsideBefore != nil && pid(outside) == outsideBefore && out.isRunning)

        // A missing server
        kill(pid(kitchenApi)!.pid, SIGTERM); _ = await until { PortProbe.test(kitchenApi) == .free }; await m.refresh()
        check("a group with a missing server says so", m.state(group("Kitchen")) == .partly && m.detail(group("Kitchen")).hasPrefix("2 of 3 running"))
        let kitchenWeb = pid(web); m.start(group("Kitchen")); await settled()
        check("Start missing starts only that one", m.state(group("Kitchen")) == .running && pid(web) == kitchenWeb)

        // Killed on its own, then started with its group right away: no warning about its own start
        m.card = nil; m.askStop(m.rows.first { $0.port == kitchenApi }!); _ = await until { m.card != nil }
        guard case .confirm(let quick)? = m.card else { check("Kill asks first", false); finish() }
        m.stop(quick, .withWatcher); _ = await until { success()?.hasPrefix("Stopped") == true }
        m.start(group("Kitchen")); await settled()
        try? await Task.sleep(for: .seconds(6))
        check("starting again at once is not reported as taken", success()?.hasPrefix("Kitchen is running") == true && m.state(group("Kitchen")) == .running)

        // Branches, also of servers that don't run, and the tab
        let git = dir + "/projects/demo/.git", folder = dir + "/projects/demo"
        func head(_ s: String) { try! s.write(toFile: git + "/HEAD", atomically: true, encoding: .utf8) }
        await m.refresh()
        check("no Git means unknown", m.checkouts[folder] == .unknown)
        try fm.createDirectory(atPath: git, withIntermediateDirectories: true)
        head("ref: refs/heads/feature/one\n"); await m.refresh()
        check("the branch of a saved server shows", m.checkouts[folder] == .branch("feature/one"))
        head("ref: refs/heads/main\n"); await m.refresh()
        check("another branch shows after a checkout", m.checkouts[folder] == .branch("main") && m.running(group("Demo").servers[0]).map { $0.project?.branch == "main" } != false)
        try fm.removeItem(atPath: git)
        m.tab = .running; m.tab = .groups
        check("the tab is remembered", AppModel(groupStore: store, defaults: defaults).tab == .groups)

        // Problems. The port of "outsider" is taken; "broken" ends; "silent" never opens; "wrong" opens another port.
        let made = await make("Bad", ["broken", "silent", "wrong", "demo", "garden-web"]) { d in
            d.servers.removeAll { $0.name == "garden-web" }
            var x = GroupDraft.Server(GroupServer(port: outside, name: "taken", folder: dir + "/projects/demo", command: "npm run dev")); x.note = nil
            d.servers.append(x)
        }
        check("the group with problems is made", made)
        guard made else { finish() }
        m.startTimeout = 6
        m.start(group("Bad")); await settled()
        guard case .groupProblem(_, let f)? = m.card else { check("problems are shown", false); finish() }
        let by = Dictionary(uniqueKeysWithValues: f.map { ($0.server.port, $0) })
        check("each problem is explained", f.count == 4 && by[gardenApi]?.output.contains("missing.js") == true && by[silent]?.text.contains("isn't open yet") == true
              && by[wrong]?.text.contains("port \(other) instead") == true && by[outside]?.text.contains("left alone") == true)
        check("the good server of that group runs", pid(demo) != nil)
        check("the port's owner still runs", pid(outside) == outsideBefore && out.isRunning)
        let quiet = m.launched.first { $0.key.hasPrefix("\(silent) ") }?.value
        check("the silent one is remembered", quiet.map(ProcessReader.isAlive) == true)
        try project("broken", gardenApi)
        m.startTimeout = 6; m.start(group("Bad")); await settled()
        check("Try again starts the repaired one and replaces the silent one", pid(gardenApi) != nil && quiet.map(ProcessReader.isAlive) == false)

        // Env files. The editor is only noted down, never opened.
        m.card = nil
        let d = dir + "/projects/demo"
        try "MARK=\n".write(toFile: d + "/.env.example", atomically: true, encoding: .utf8)
        final class Opened: @unchecked Sendable { var list: [[String]] = [] }
        let opened = Opened()
        m.openInEditor = { opened.list.append([$0, $1]); return "a test" }
        func own() -> [ProcessIdentity] { m.rows.filter { $0.folder?.hasPrefix(dir) == true }.map(\.process.identity) }
        let pids = own()
        m.showEnv(group("Kitchen")); _ = await until { m.envPanel != nil }
        check("Env lists a group's projects and files", m.envPanel?.projects.map(\.port) == group("Kitchen").servers.map(\.port) && m.envPanel?.projects.allSatisfy { $0.real.map(\.name) == [".env"] } == true)
        check("the list opens nothing by itself", opened.list.isEmpty)
        if let p = m.envPanel?.projects.first { m.openEnv(p.real[0], of: p); _ = await until { !opened.list.isEmpty }; check("a click opens the project with that file", opened.list == [[p.root, p.root + "/.env"]]) }
        m.envPanel = nil; opened.list = []
        await m.refresh()
        check("looking at env files starts and stops nothing", !pids.isEmpty && own() == pids)
        m.askRestart(m.rows.first { $0.port == demo }!); _ = await until { m.card != nil }
        guard case .confirmRestart(let r1)? = m.card else { check("Restart asks (env)", false); finish() }
        m.restart(r1); _ = await until(20) { success() != nil }; await m.refresh()
        let oldMark = await body(demo), row = m.rows.first { $0.port == demo }!
        check("no hint right after a start", oldMark == "demo|old" && m.envChanged[row.id] == nil)
        m.showEnv(row); _ = await until { !opened.list.isEmpty }
        check("a server with one env file opens it directly", opened.list == [[d, d + "/.env"]] && m.envPanel == nil)
        try "PORT=\(demo)\nMARK=new\n".write(toFile: d + "/.env", atomically: true, encoding: .utf8); await m.refresh()
        let still = await body(demo)
        check("a changed env file is pointed out, nothing restarts by itself", m.envChanged[row.id] == [".env"] && still == "demo|old")
        m.card = nil; m.askRestart(row); _ = await until { m.card != nil }
        guard case .confirmRestart(let r2)? = m.card else { check("Restart asks after a change", false); finish() }
        m.restart(r2); _ = await until(20) { success() != nil }; await m.refresh()
        let newMark = await body(demo)
        check("Restart uses the new value and the hint is gone", newMark == "demo|new" && m.envChanged.isEmpty)

        // Stopping
        m.card = nil; m.askStop(group("Bad")); _ = await until { m.card != nil }
        guard case .group(let bad)? = m.card else { check("Stop asks first", false); finish() }
        check("Stop lists running and silent servers, never the outsider", Set(bad.stops.map(\.server.port)) == [gardenApi, demo] && bad.unopened.contains { $0.port == silent } && bad.starts == nil)
        m.run(bad); await settled()
        check("Stop ends them all", success()?.hasPrefix("Stopped Bad") == true && m.launched.keys.allSatisfy { !$0.hasPrefix("\(silent) ") && !$0.hasPrefix("\(wrong) ") } && PortProbe.test(other) == .free && PortProbe.test(demo) == .free)
        check("the other group still runs", m.state(group("Kitchen")) == .running && out.isRunning)

        m.start(group("Garden")); await settled()
        if case .groupProblem(_, let p)? = m.card { check("a port used by another group's server is reported, not taken", p.map(\.server.port) == [web] && pid(web) == kitchenWeb) } else { check("a port used by another group's server is reported, not taken", false) }
        m.card = nil; m.askStop(group("Garden")); _ = await until { m.card != nil }
        guard case .group(let garden)? = m.card else { check("Stop Garden asks", false); finish() }
        check("Stop keeps a server that another running group needs", garden.stops.map(\.server.port) == [gardenApi] && garden.kept.map(\.port) == [photos])
        m.run(garden); await settled()
        m.card = nil; m.askStop(group("Kitchen")); _ = await until { m.card != nil }
        guard case .group(let kitchen)? = m.card else { check("Stop Kitchen asks", false); finish() }
        check("the last group stops the shared server too", Set(kitchen.stops.map(\.server.port)) == [web, kitchenApi, photos] && kitchen.kept.isEmpty)
        m.run(kitchen); await settled()
        check("everything of the groups is stopped", [web, gardenApi, kitchenApi, photos, demo].allSatisfy { PortProbe.test($0) == .free } && pid(outside) == outsideBefore)

        // Changing
        m.edit(group("Demo")); m.draft!.name = "Demo 2"; m.saveDraft()
        check("a group can be renamed", m.serverGroups.map(\.name).sorted() == ["Bad", "Demo 2", "Garden", "Kitchen"])
        m.edit(group("Demo 2")); m.deleteDraft()
        check("deleting a group keeps its project", (try? store.load().count) == 3 && fm.fileExists(atPath: dir + "/projects/demo/package.json"))
        check("groups are there after a restart of the app", AppModel(groupStore: store, defaults: defaults).serverGroups == m.serverGroups)
        finish()
    }
}
