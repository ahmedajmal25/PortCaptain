import AppKit
@testable import PortCore
import SwiftUI

/// Renders the app's real views with sample data to PNG files: `make snapshots`
@main @MainActor struct Snapshot {
    static func l(_ port: Int, _ pid: Int32, _ name: String, _ p: ProjectInfo?, up: Double, _ kind: Kind = .dev, _ origin: Origin = .unknown,
                  _ addr: [String] = ["127.0.0.1"], label: String? = nil, note: String? = nil, conflict: Bool = false, args: [String] = [], brew: String? = nil) -> Listener {
        let start = ProcessIdentity(pid: pid, startSec: Int64(Date().timeIntervalSince1970 - up), startUsec: 0)
        return Listener(port: port, process: .init(identity: start, ppid: 1, uid: getuid(), path: "/opt/homebrew/bin/" + name, args: args.isEmpty ? [name, "server.js"] : args),
                        addresses: addr, kind: kind, label: label, project: p, folder: p?.folder ?? "/", note: note, origin: origin,
                        memory: 142_000_000, cpuPercent: 1.4, workers: [], conflict: conflict, brewService: brew)
    }
    static func p(_ name: String, _ path: String, _ branch: String? = nil, group: String? = nil, root: String? = nil) -> ProjectInfo {
        let f = NSHomeDirectory() + "/Projects/" + path
        return .init(name: name, groupName: group ?? name, folder: f, root: root.map { NSHomeDirectory() + "/Projects/" + $0 } ?? f, branch: branch, hasMarker: true)
    }
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let claude = Origin(tool: .claude, sessionClosed: true)
        let web = l(3000, 4211, "node", p("shop / web", "shop/apps/web", "main", group: "shop", root: "shop"), up: 7200, .dev, .init(tool: .claude, sessionClosed: false), ["::"], args: ["node", "/Users/me/Projects/shop/node_modules/.bin/next", "dev", "--port", "3000"])
        let rows = [web,
            l(3001, 4212, "node", p("shop / api", "shop/apps/api", "main", group: "shop", root: "shop"), up: 7190, .dev, claude),
            l(5173, 990, "node", p("portfolio", "portfolio", "feature/a-very-long-branch-name-for-testing"), up: 200_000, .dev, .init(tool: .cursor)),
            l(5174, 991, "node", p("portfolio", "portfolio-copy", "main"), up: 300, .dev, .init(tool: .terminal), conflict: true),
            l(8000, 77, "python3.12", p("old-api", "old-api"), up: 60, note: "Folder was deleted or can't be read"),
            l(6379, 1052, "redis-server", nil, up: 9000, .database, label: "Redis", brew: "redis")]
        let out = CommandLine.arguments[1]
        // Everything has to fit on the screen. Another height can be given, such as 640 for a small laptop.
        WindowSize.screen = CommandLine.arguments.dropFirst(2).first.flatMap(Double.init).map { CGFloat($0) }
        let screen = WindowSize.screen ?? NSScreen.main?.visibleFrame.height ?? 800
        var tallest: CGFloat = 0, tooTall: [String] = []
        defer { print("Tallest window: \(Int(tallest)) of \(Int(screen))" + (tooTall.isEmpty ? "" : ". TOO TALL: \(tooTall)")) }
        func shot(_ name: String, _ rows: [Listener], error: String? = nil, _ edit: (AppModel) -> Void = { _ in }) throws {
            for dark in [false, true] {
                let m = AppModel(preview: rows, error: error); m.showAll = false; edit(m)
                let v = NSHostingView(rootView: ContentView(model: m).background(Color(nsColor: .windowBackgroundColor)))
                let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 440, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.contentView = v
                for _ in 0..<3 { w.setContentSize(v.fittingSize); v.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                if name == "scrolled" { // scroll the list halfway, as a user would
                    func find(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(find).first }
                    if let s = find(v), let d = s.documentView {
                        s.contentView.scroll(to: NSPoint(x: 0, y: (d.frame.height - s.contentView.bounds.height) / 2)); s.reflectScrolledClipView(s.contentView)
                        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                    } else { print("no scroll view found") }
                }
                tallest = max(tallest, v.fittingSize.height); if v.fittingSize.height > screen - 60 { tooTall.append(name) }
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)-\(dark ? "dark" : "light").png"))
            }
        }
        let plan = StopPlan(listener: web, ancestors: [], otherPorts: [9229], neighbours: [])
        try shot("list", rows)
        // The picture in the README
        func demo(_ x: Listener, _ megabytes: UInt64, _ cpu: Double) -> Listener { var x = x; x.memory = numericCast(megabytes * 1_048_576); x.cpuPercent = cpu; return x }
        let shopOrigin = Origin(tool: .vscode)
        let readme = [
            demo(l(3000, 4211, "node", p("shop / web", "shop/apps/web", "main", group: "shop", root: "shop"), up: 7200, .dev, shopOrigin, ["::"]), 412, 1.8),
            demo(l(3001, 4212, "node", p("shop / api", "shop/apps/api", "main", group: "shop", root: "shop"), up: 7190, .dev, shopOrigin), 186, 0.4),
            demo(l(5173, 990, "node", p("portfolio", "portfolio", "new-gallery"), up: 200_000, .dev, .init(tool: .cursor)), 143, 0.1),
            demo(l(5174, 991, "node", p("portfolio", "portfolio-copy", "main"), up: 300, .dev, .init(tool: .terminal)), 138, 0.2),
            demo(l(8000, 1207, "python3.12", p("weather-api", "weather-api", "main"), up: 2700, .dev, .init(tool: .terminal)), 64, 0.3),
            demo(l(6379, 1052, "redis-server", nil, up: 9000, .database, label: "Redis", brew: "redis"), 5, 0.2)]
        func stopped(_ port: Int, _ name: String, _ command: [String]) -> Stopped {
            let x = l(port, 1, "node", p(name, name, "main"), up: 60, .dev)
            return Stopped(listener: x, launch: Launch(sample: command, folder: x.folder ?? "/", port: port))
        }
        let old = [stopped(4000, "blog", ["npm", "run", "dev"]), stopped(8080, "docs-site", ["hugo", "server", "--port", "8080"])]
        func part(_ port: Int, _ name: String, _ folder: String) -> GroupServer { GroupServer(port: port, name: name, folder: NSHomeDirectory() + "/Projects/" + folder, command: "npm run dev") }
        let groups = [ServerGroup(name: "Shop", servers: [part(3000, "web", "shop/apps/web"), part(3001, "api", "shop/apps/api")]),
                      ServerGroup(name: "Travel site", servers: [part(3100, "web", "travel/web"), part(3101, "api", "travel/api"), part(3102, "maps", "travel/maps")])]
        let onBranches = Dictionary(uniqueKeysWithValues: groups.flatMap(\.servers).map { ($0.folder, Checkout.branch($0.name == "maps" ? "offline-maps" : "main")) })
        func inGroups(_ m: AppModel) { m.serverGroups = groups; m.checkouts = onBranches; m.tab = .groups }
        try shot("readme", readme) { $0.stopped = [old[0]]; $0.serverGroups = groups }
        try shot("readme-groups", readme) { inGroups($0) }
        try shot("readme-env", readme) { m in
            m.serverGroups = groups
            m.envPanel = EnvPanel(title: "Travel site", projects: zip(groups[1].servers, [[".env.local", ".env"], [".env"], [".env"]]).map { s, names in
                EnvPanel.Project(id: s.key, port: s.port, name: s.name, root: s.folder, files: (names + [".env.example"]).map { EnvFile(path: s.folder + "/" + $0, modified: Date()) })
            })
        }
        // The scenes of the demo in the README, put together by demo.py
        let shop = groups[0], travel = groups[1], ours = Origin(tool: .portcaptain)
        func trip(_ port: Int, _ name: String, _ megabytes: UInt64) -> Listener { demo(l(port, Int32(port + 2000), "node", p("travel-" + name, "travel/" + name, name == "maps" ? "offline-maps" : "main"), up: 4, .dev, ours), megabytes, 1.2) }
        let trips = [trip(3100, "web", 398), trip(3101, "api", 171), trip(3102, "maps", 126)], redis = readme[5]
        let before = [readme[0], readme[1], redis]
        let shopStops = zip(shop.servers, before).map { (from: "Shop", server: $0, plan: StopPlan(listener: $1, ancestors: [], otherPorts: [], neighbours: [])) }
        try shot("demo1", before) { inGroups($0) }
        try shot("demo2", before) { inGroups($0); $0.card = .group(GroupChange(group: travel, starts: travel.servers, stops: shopStops)) }
        try shot("demo3", before) { inGroups($0); $0.busyGroup = travel.id
            $0.card = .progress(GroupProgress(title: "Switching to Travel site", text: "Stopping 2 servers.", lines: shop.servers.map { ($0, .busy) })) }
        try shot("demo4", [redis]) { inGroups($0); $0.busyGroup = travel.id; 
            $0.card = .progress(GroupProgress(title: "Switching to Travel site", text: "", lines: travel.servers.map { ($0, .busy) })) }
        try shot("demo5", [trips[1], redis]) { inGroups($0); $0.busyGroup = travel.id
            $0.card = .progress(GroupProgress(title: "Switching to Travel site", text: "", lines: travel.servers.map { ($0, $0.port == 3101 ? .ready : .busy) })) }
        try shot("demo6", [trips[1], trips[2], redis]) { inGroups($0); $0.busyGroup = travel.id
            $0.card = .progress(GroupProgress(title: "Switching to Travel site", text: "", lines: travel.servers.map { ($0, $0.port == 3100 ? .busy : .ready) })) }
        try shot("demo7", trips + [redis]) { inGroups($0); $0.card = .success("Travel site is running\nPorts 3100, 3101, 3102") }
        let envs = EnvPanel(title: "Travel site", projects: travel.servers.map { s in
            EnvPanel.Project(id: s.key, port: s.port, name: s.name, root: s.folder, files: [EnvFile(path: s.folder + (s.name == "web" ? "/.env.local" : "/.env"), modified: Date())]) })
        try shot("demo8", trips + [redis]) { inGroups($0); $0.envPanel = envs }
        try shot("demo9", trips + [redis]) { inGroups($0); $0.envPanel = envs; $0.toast = ("In VS Code", true) }
        try shot("stopped", Array(readme.prefix(2))) { $0.stopped = old }
        try shot("allstopped", []) { $0.stopped = old }
        try shot("restart", Array(readme.prefix(2))) {
            var plan = StopPlan(listener: readme[0], ancestors: [], otherPorts: [], neighbours: [])
            plan.launch = Launch(sample: ["/bin/sh", "-c", "cd apps/web && npm run dev"], folder: readme[0].folder ?? "/", port: 3000)
            $0.card = .confirmRestart(plan); $0.expanded = [readme[0].id]
        }
        try shot("details", [web]) { $0.expanded = [web.id]; $0.card = .confirm(plan) }
        try shot("database", [rows[5]]) { $0.card = .confirmDatabase(StopPlan(listener: rows[5], ancestors: [], otherPorts: [], neighbours: [])) }
        try shot("watcher", [web]) { $0.card = .watcher(message: "Port 3000 was taken again by shop / web (node, PID 4300). node (PID 4200) restarted it.", Watcher(process: web.process, willStop: [web.process, rows[1].process]), port: 3000) }
        let left = l(1, 4200, "node", nil, up: 7200, args: ["node", "--watch-path=./src", "-r", "ts-node/register", "./src/server.ts"]).process
        try shot("leftover", Array(rows.dropFirst())) {
            let s = Stopped(listener: web, launch: Launch(sample: ["npm", "run", "dev"], folder: "/", port: 3000))
            $0.stopped = [s]; $0.card = .leftovers([Leftover(server: s, process: Watcher(process: left, willStop: [left]))], message: "")
        }
        let c = Origin(tool: .claude, sessionClosed: false)
        func svc(_ port: Int, _ name: String, _ dir: String, _ branch: String) -> Listener { l(port, Int32(port), "node", p(name, dir, branch), up: 60, .dev, c, ["::"]) }
        let seven = [svc(3000, "garden-shop-website", "garden-shop-website", "fix/long-plant-names-on-cards"), svc(3001, "shared-photo-server", "shared-photo-server", "dev"), rows[5],
            svc(7001, "seed-catalog", "garden-parts-seed-catalog", "test"), svc(7002, "garden-parts-local-weather-report", "garden-parts-local-weather-report", "test"),
            svc(7003, "starter-kit", "garden-parts-watering-planner", "test"), svc(7080, "garden-door", "garden-parts-garden-door", "feature/new-calendar-layout")]
        try shot("seven", seven)
        try shot("allrunning", seven) { $0.card = .success(AppModel.runningAgain(seven)) }
        try shot("allkilled", [rows[5]]) { $0.card = .success(AppModel.allStopped("all dev servers", seven)) }
        try shot("misleading", [seven[5]]) { $0.card = .confirm(StopPlan(listener: seven[5], ancestors: [], otherPorts: [], neighbours: [])) }
        let nm = l(7001, 5961, "node", nil, up: 60, args: ["node", "/Users/me/Side Projects/garden-parts-seed-catalog/node_modules/.bin/nodemon", "./src/server.ts", "--watch", "src", "--ext", "ts,json"]).process
        let w = Watcher(process: nm, willStop: [nm])
        try shot("nodemon", seven) { $0.card = .watcher(message: "seed-catalog is stopped and port 7001 is free. But \(w.name) (PID 5961) is still running and may start it again.", w, port: 7001) }
        let many = seven.filter { $0.kind == .dev }.enumerated().map { i, s in
            let n = l(1, Int32(5000 + i), "node", nil, up: 60, args: ["node", "/x/node_modules/.bin/nodemon", "a.ts"]).process
            return StopPlan(listener: s, ancestors: [], otherPorts: [], neighbours: [], watcher: i > 1 ? Watcher(process: n, willStop: [n, s.process]) : nil)
        }
        try shot("killall", seven) { $0.card = .confirmGroup(title: "Kill all 6 dev servers?", name: "all dev servers", plans: many) }
        let one = seven[3], full = l(1, 8830, "node", nil, up: 60, args: ["node", "/Users/me/Side Projects/garden-parts-seed-catalog/node_modules/.bin/nodemon", "./src/server.ts"]).process
        try shot("onestep", seven) { $0.card = .confirm(StopPlan(listener: one, ancestors: [], otherPorts: [], neighbours: [], watcher: Watcher(process: full, willStop: [full, one.process]))) }
        // Everything long at once: nothing may be cut off at the window edge.
        var worst = l(65535, 99999, "python3.12", p("a-really-long-package-name-for-a-service", "a-really-long-folder-name-for-a-service-backend", "feature/very-long-branch-name-here"), up: 900_000, .dev, claude, ["::"], note: "Folder was deleted or can't be read", conflict: true)
        worst.memory = 12_400_000_000; worst.cpuPercent = 187.4
        try shot("worst", [worst] + seven.prefix(3))
        try shot("copied", Array(seven.prefix(2))) { $0.toast = ("Copied 3002", true) }
        try shot("badport", Array(seven.prefix(2))) { $0.freeStart = "99999"; $0.toast = ("Not a valid port", false) }
        let nine = Array(seven.prefix(2)) + [svc(3005, "garden-planner-dashboard", "my-planner", "feature/new-calendar-layout")] + seven[2...5]
            + [svc(7004, "plant-diary", "garden-parts-plant-diary", "feature/new-calendar-layout"), seven[6]]
        try shot("nine", nine)
        // Groups
        func server(_ l: Listener, _ name: String, _ command: String = "npm run start:dev") -> GroupServer { GroupServer(port: l.port, name: name, folder: l.folder!, command: command) }
        func off(_ port: Int, _ name: String, _ folder: String, _ command: String = "npm run start:dev") -> GroupServer { GroupServer(port: port, name: name, folder: NSHomeDirectory() + "/Projects/" + folder, command: command) }
        let shared = server(nine[1], "photo-server")
        let garden = ServerGroup(name: "Garden", servers: [server(nine[0], "web", "npm run dev"), shared, server(nine[2], "planner", "npm run dev"), server(nine[4], "seed-catalog"), server(nine[5], "weather-report"), server(nine[6], "watering-planner"), server(nine[7], "plant-diary"), server(nine[8], "garden-door")])
        let kitchen = ServerGroup(name: "Kitchen", servers: [off(3010, "web", "kitchen-recipe-website", "npm run dev"), shared, off(7101, "seed-catalog", "kitchen-parts-recipe-search"), off(7102, "weather-report", "kitchen-parts-timer-sounds"), off(7103, "watering-planner", "kitchen-parts-shopping-lists"), off(7104, "plant-diary", "kitchen-parts-meal-plans"), off(7180, "garden-door", "kitchen-parts-web-entry")])
        let demoGroup = ServerGroup(name: "Demo", servers: [off(4100, "landing", "landing"), off(4101, "docs", "docs")])
        func stops(_ g: ServerGroup, _ from: String) -> [(from: String, server: GroupServer, plan: StopPlan)] {
            g.servers.compactMap { s in nine.first(where: s.matches).map { (from, s, StopPlan(listener: $0, ancestors: [], otherPorts: [], neighbours: [])) } }
        }
        let names = ["feature/new-calendar-layout-for-mobile", "main", "fix/long-plant-names", "test", "feature/new-calendar-layout"]
        func checkouts(_ gs: [ServerGroup]) -> [String: Checkout] { Dictionary(gs.flatMap(\.servers).enumerated().map { ($1.folder, .branch(names[$0 % names.count])) }, uniquingKeysWith: { a, _ in a }) }
        func grouped(_ m: AppModel, _ gs: [ServerGroup]) { m.serverGroups = gs; m.tab = .groups; m.checkouts = checkouts(gs) }
        try shot("g-running", nine) { grouped($0, [garden, kitchen, demoGroup]); $0.tab = .running }
        try shot("g-list", nine) { grouped($0, [garden, kitchen, demoGroup]) }
        try shot("g-closed", nine) { grouped($0, [garden, kitchen, demoGroup]); $0.collapsed = [garden.id, kitchen.id]; $0.checkouts[demoGroup.servers[0].folder] = .folderMissing; $0.checkouts[demoGroup.servers[1].folder] = .unknown }
        try shot("g-none", Array(nine.prefix(3))) { $0.tab = .groups }
        try shot("g-partly", Array(nine.prefix(4))) { grouped($0, [garden, demoGroup]) }
        try shot("one", [rows[5]]) { $0.serverGroups = [garden, kitchen, demoGroup] }
        try shot("g-off", []) { $0.serverGroups = [garden, kitchen] }
        func files(_ names: [String]) -> [EnvFile] { names.map { EnvFile(path: "/x/" + $0, modified: Date()) } }
        let env = kitchen.servers.enumerated().map { i, s in EnvPanel.Project(id: s.key, port: s.port, name: s.name, root: s.folder, files: files([[".env.local", ".env", ".env.example"], [".env.development", ".env.example"], [], [".env"], [".env"], [".env", ".env.staging-test-accounts"], [".env"]][i])) }
        try shot("e-panel", nine) { $0.serverGroups = [garden, kitchen]; $0.envPanel = EnvPanel(title: "Kitchen", projects: env); $0.toast = ("In VS Code", true) }
        try shot("e-examples", nine) { $0.serverGroups = [garden, kitchen]; $0.envPanel = EnvPanel(title: "Kitchen", projects: env, showExamples: true) }
        try shot("e-hint", Array(nine.prefix(5))) { $0.serverGroups = [garden, kitchen]; $0.envChanged = [nine[4].id: [".env"], nine[1].id: [".env.development", ".env"]]; $0.expanded = [nine[1].id] }
        let change = GroupChange(group: kitchen, starts: kitchen.servers.filter { $0.port != 3001 }, stops: stops(garden, "Garden").filter { $0.server.port != 3001 }, kept: [shared])
        try shot("g-switch", nine) { $0.serverGroups = [garden, kitchen]; $0.card = .group(change) }
        var three = change; three.stops[6 - 1].from = "Demo"; three.blocked = [(kitchen.servers[0], "portfolio")]
        try shot("g-switch3", nine) { $0.serverGroups = [garden, kitchen, demoGroup]; $0.card = .group(three) }
        try shot("g-stop", nine) { $0.serverGroups = [garden, kitchen]; $0.card = .group(GroupChange(group: garden, stops: stops(garden, "Garden"))) }
        try shot("g-progress", Array(nine.prefix(4))) { m in m.serverGroups = [garden, kitchen]; m.busyGroup = kitchen.id
            m.card = .progress(GroupProgress(title: "Switching to Kitchen", text: "", lines: kitchen.servers.enumerated().map { ($1, $1.port == 3001 ? .kept : $0 < 3 ? .ready : $0 == 5 ? .failed : .busy) })) }
        try shot("g-problem", Array(nine.prefix(4))) { $0.serverGroups = [garden, kitchen]
            $0.card = .groupProblem(kitchen, [GroupFailure(server: kitchen.servers[3], text: "Ended right after the start:", output: "Error: connect ECONNREFUSED 127.0.0.1:5432\n    at TCPConnectWrap.afterConnect\nnpm error Lifecycle script `start:dev` failed"),
                                          GroupFailure(server: kitchen.servers[0], text: "Port 3010 is used by portfolio. It was left alone.", output: "")]) }
        try shot("g-done", nine) { $0.serverGroups = [garden, kitchen]; $0.card = .success("Kitchen is running\nPorts 3001, 3010, 7101, 7102, 7103, 7104, 7180") }
        func pick(_ s: GroupServer, port: Int? = nil) -> ProjectSuggestion { ProjectSuggestion(folder: s.folder, name: s.name, command: s.command, port: port ?? s.port, source: "its .env file", fixedPort: false) }
        let projects = (kitchen.servers + garden.servers.filter { $0.port != 3001 }).map { pick($0) } + [ProjectSuggestion(folder: "/x/prototype", name: "prototype", command: "npm run dev", port: nil, source: nil, fixedPort: false)]
        let chosen = kitchen.servers.map { GroupDraft.Server($0, note: $0.port == 3010 ? "3000 is used by Garden" : nil) }
        let root = NSHomeDirectory() + "/Projects"
        try shot("g-new", nine) { $0.serverGroups = [garden]; $0.draft = GroupDraft(name: "Kitchen", servers: chosen, root: root, projects: projects) }
        try shot("g-empty", []) { $0.draft = GroupDraft() }
        try shot("g-edit", nine) { $0.serverGroups = [garden, kitchen]; $0.draft = GroupDraft(original: kitchen.id, name: "Kitchen", servers: chosen, picking: false, root: root, open: chosen[2].id) }
        try shot("g-error", nine) { $0.serverGroups = [garden, kitchen]; $0.draft = GroupDraft(original: kitchen.id, name: "Kitchen", servers: Array(chosen.prefix(2)), picking: false, root: root, error: "seed-catalog: Enter its port.", confirmDelete: true) }
        try shot("x-problem", nine) { $0.card = .problem((1...9).map { "Port \(7000 + $0): the server could not be stopped, because its process belongs to something else that PortCaptain never touches." }.joined(separator: "\n")) }
        var blocked = change; blocked.blocked = kitchen.servers.filter { $0.port != 3001 }.map { ($0, "portfolio") }
        try shot("x-blocked", nine) { grouped($0, [garden, kitchen, demoGroup]); $0.card = .group(blocked) }
        try shot("x-env", nine) { $0.envPanel = EnvPanel(title: "Kitchen", projects: env + env.map { EnvPanel.Project(id: $0.id + "b", port: $0.port, name: $0.name, root: $0.root, files: $0.files) }, showExamples: true) }
        try shot("many", nine + nine.map { var x = $0; x.port += 100; return x })
        try shot("scrolled", nine + nine.map { var x = $0; x.port += 100; return x })
        try shot("opened", Array(seven.prefix(2))) { $0.expanded = [seven[0].id] }
        try shot("twins", [l(4000, 1, "node", p("shop", "one/shop", "main"), up: 60), l(4001, 2, "node", p("shop", "two/shop", "feature"), up: 90)])
        try shot("empty", [])
        try shot("error", [], error: "Could not read listening ports: lsof took too long")
        try shot("free", rows) { $0.search = "4000"; RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        try shot("success", [rows[2]]) { $0.card = .success("Stopped shop / web. Port 3000 is free.") }
    }
}
