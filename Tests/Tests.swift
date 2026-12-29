import Foundation
import Testing
@testable import PortCore

@main struct Runner { static func main() async { await Testing.__swiftPMEntryPoint() as Never } }

func id(_ pid: Int32, _ start: Int64 = 1000) -> ProcessIdentity { .init(pid: pid, startSec: start, startUsec: 5) }
func proc(_ pid: Int32, _ path: String, _ args: [String] = [], start: Int64 = 1000, ppid: Int32 = 1, uid: UInt32 = getuid()) -> ProcessSummary {
    .init(identity: id(pid, start), ppid: ppid, uid: uid, path: path, args: args)
}

@Suite struct LsofTests {
    @Test func parsesProcessesAndSockets() {
        let s = LsofParser.parseListeners("p100\ncnode\nu501\nf12\ntIPv4\nd0xa\nn127.0.0.1:3000\nf13\ntIPv6\nd0xb\nn[::1]:3000\np200\ncpython3.12\nu501\nf4\ntIPv6\nd0xc\nn*:8000\n")
        #expect(s.count == 3)
        #expect(s[0] == RawSocket(pid: 100, uid: 501, command: "node", isIPv6: false, device: "0xa", address: "127.0.0.1", port: 3000))
        #expect(s[1].address == "::1" && s[1].isIPv6 && s[1].pid == 100)
        #expect(s[2].pid == 200 && s[2].address == "*" && s[2].command == "python3.12")
    }
    @Test func ignoresGarbage() {
        #expect(LsofParser.parseListeners("").isEmpty)
        #expect(LsofParser.parseListeners("p1\nf3\nn*:*\nf4\nn127.0.0.1:99999\nf5\nn127.0.0.1:1->127.0.0.1:2\nf6\n").isEmpty)
    }
    @Test func acceptsListenSuffix() { #expect(LsofParser.splitName("*:3000 (LISTEN)")?.1 == 3000) }
    @Test func parsesFoldersWithSpaces() {
        #expect(LsofParser.parseFolders("p10\nfcwd\nn/Users/me/My App\np11\nfcwd\np12\nfcwd\nn/tmp/x\n") == [10: "/Users/me/My App", 12: "/tmp/x"])
    }
    @Test(arguments: [("*", true), ("0.0.0.0", true), ("::", true), ("192.168.1.4", true), ("127.0.0.1", false), ("::1", false), ("fe80::1%lo0", false)])
    func networkReach(_ a: String, _ expected: Bool) { #expect(LsofParser.isNetworkReachable(a) == expected) }
}

final class TempDir {
    let path: String
    init() { path = ProjectDetector.canonical(NSTemporaryDirectory()) + "/pp-" + UUID().uuidString; try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    @discardableResult func dir(_ p: String) -> String { try! FileManager.default.createDirectory(atPath: path + "/" + p, withIntermediateDirectories: true); return path + "/" + p }
    func file(_ p: String, _ text: String = "") { dir((p as NSString).deletingLastPathComponent); try! text.write(toFile: path + "/" + p, atomically: true, encoding: .utf8) }
}

@Suite struct ProjectTests {
    let t = TempDir()
    @Test func usesPackageName() throws {
        t.file("folder/package.json", #"{"name":"my-site"}"#)
        let p = try #require(ProjectDetector().detect(folder: t.dir("folder/src/deep")))
        #expect(p.name == "my-site" && p.folder == t.path + "/folder" && p.branch == nil)
    }
    @Test func fallsBackToFolderName() {
        t.file("api/pyproject.toml"); t.file("broken/package.json", "{not json"); t.file("empty/package.json", #"{"name":""}"#)
        #expect(ProjectDetector().detect(folder: t.path + "/api")?.name == "api")
        #expect(ProjectDetector().detect(folder: t.path + "/broken")?.name == "broken")
        #expect(ProjectDetector().detect(folder: t.path + "/empty")?.name == "empty")
    }
    @Test func monorepo() throws {
        t.file("shop/.git/HEAD", "ref: refs/heads/feature/cart\n"); t.file("shop/apps/web/package.json", #"{"name":"@shop/web"}"#)
        let p = try #require(ProjectDetector().detect(folder: t.path + "/shop/apps/web"))
        #expect(p.name == "shop / web" && p.groupName == "shop" && p.root == t.path + "/shop" && p.branch == "feature/cart")
    }
    @Test func workspaceWithoutGit() {
        t.file("ws/package.json", #"{"name":"suite","workspaces":["a"]}"#); t.file("ws/a/package.json", #"{"name":"a"}"#)
        #expect(ProjectDetector().detect(folder: t.path + "/ws/a")?.name == "suite / a")
    }
    @Test func worktreeAndDetachedHead() {
        t.file("main/.git/worktrees/w/HEAD", "ref: refs/heads/fix\n"); t.file("w/.git", "gitdir: ../main/.git/worktrees/w\n")
        t.file("d/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        #expect(ProjectDetector().detect(folder: t.path + "/w")?.branch == "fix")
        #expect(ProjectDetector().detect(folder: t.path + "/d")?.branch == "detached at 0123456")
        #expect(ProjectDetector().checkout(folder: t.path + "/w") == .branch("fix"))
        #expect(ProjectDetector().checkout(folder: t.path + "/gone") == .folderMissing)
        #expect(ProjectDetector().checkout(folder: t.dir("plain")) == .unknown)
    }
    @Test func homeFolderRepoIsNotAProject() throws {
        t.file("home/.git/HEAD", "ref: refs/heads/main"); t.file("home/package.json", #"{"name":"home"}"#)
        let d = ProjectDetector(home: t.path + "/home")
        #expect(d.detect(folder: t.path + "/home") == nil)
        let p = try #require(d.detect(folder: t.dir("home/notes")))
        #expect(p.name == "notes" && !p.hasMarker && p.branch == nil)
    }
    @Test func nodeModulesBelongToProject() {
        t.file("app/package.json", #"{"name":"app"}"#); t.file("app/node_modules/vite/package.json", #"{"name":"vite"}"#)
        #expect(ProjectDetector().detect(folder: t.path + "/app/node_modules/vite")?.name == "app")
    }
    @Test(arguments: [("starter-kit", "big-garden-parts-watering-planner", true), ("seed-catalog", "big-garden-parts-seed-catalog", false),
                      ("shop / web", "web", false), ("shop / ui", "storefront", true), ("@acme/my_site", "my-site", false), ("web", "web-copy", false)])
    func flagsMisleadingNames(_ name: String, _ dir: String, _ differs: Bool) {
        let p = ProjectInfo(name: name, groupName: name, folder: "/x/" + dir, root: "/x/" + dir, branch: nil, hasMarker: true)
        #expect((p.differingFolderName != nil) == differs)
    }
    @Test func deletedFolderDoesNotCrash() { #expect(ProjectDetector().detect(folder: t.path + "/gone/x")?.name == "x") }
    @Test func systemFolders() { #expect(ProjectDetector().detect(folder: "/") == nil && ProjectDetector().detect(folder: "/opt/homebrew/var/db/redis") == nil) }
}

@Suite struct OriginTests {
    let server = id(50, 2000)
    func detect(_ a: [ProcessSummary], _ m: EnvMarkers = .init(), lookup: @escaping (Int32) -> ProcessSummary? = { _ in nil }) -> DetectedOrigin? {
        OriginDetector.detect(ancestors: a, markers: m, serverStart: server, lookup: lookup)
    }
    let zsh = proc(40, "/bin/zsh", ["zsh"])
    let claude = proc(30, "/Users/me/.local/share/claude/versions/2.1.0", ["claude"])

    @Test func nearestParentWins() {
        let cursor = proc(20, "/Applications/Cursor.app/Contents/MacOS/Cursor")
        #expect(detect([zsh, claude, cursor])?.tool == .claude)
        #expect(detect([zsh, cursor])?.tool == .cursor)
        #expect(detect([zsh, claude])?.session == claude.identity)
    }
    @Test func recognisesTools() {
        func tool(_ p: String, _ a: [String] = []) -> Tool? { SessionClassifier.tool(path: p, args: a) }
        #expect(tool("/opt/homebrew/bin/node", ["node", "/x/@anthropic-ai/claude-code/cli.js"]) == .claude)
        #expect(tool("/opt/homebrew/bin/node", ["node", "/Users/me/.grok/agent-host-daemon/versions/a/worker.js"]) == .grok)
        #expect(tool("/Applications/Visual Studio Code.app/Contents/MacOS/Electron") == .vscode)
        #expect(tool("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal") == .terminal)
        #expect(tool("/opt/homebrew/bin/node", ["node", "/Users/me/claude-demo/server.js"]) == nil)
    }
    @Test func recognisesMoreTools() {
        func tool(_ p: String, _ a: [String] = []) -> Tool? { SessionClassifier.tool(path: p, args: a) }
        #expect(tool("/opt/homebrew/Cellar/node/26/bin/node", ["node", "/opt/homebrew/bin/gemini"]) == .gemini)
        #expect(tool("/opt/homebrew/bin/node", ["node", "/x/node_modules/@openai/codex/bin/codex.js"]) == .codex)
        #expect(tool("/opt/homebrew/bin/codex", ["codex"]) == .codex)
        #expect(tool("/opt/homebrew/bin/python3.12", ["python", "/Users/me/.local/bin/aider"]) == .aider)
        #expect(tool("/Applications/Windsurf.app/Contents/MacOS/Electron") == .windsurf)
        #expect(tool("/Applications/WebStorm.app/Contents/MacOS/webstorm") == .jetbrains)
        #expect(tool("/Applications/PortCaptain.app/Contents/MacOS/PortCaptain") == .portcaptain)
        // The user's own servers must never be taken for a tool.
        #expect(tool("/Applications/IntelliJ IDEA.app/Contents/jbr/Contents/Home/bin/java", ["java", "-jar", "app.jar"]) == nil)
        #expect(tool("/opt/homebrew/bin/node", ["node", "/Users/me/gemini/server.js"]) == nil)
        #expect(tool("/opt/homebrew/bin/node", ["node", "/Users/me/app/node_modules/.bin/copilot"]) == nil)
    }
    @Test func startedFromThisAppHasNoSessionToClose() {
        let app = proc(30, "/Applications/PortCaptain.app/Contents/MacOS/PortCaptain")
        #expect(detect([zsh, app]) == DetectedOrigin(tool: .portcaptain, session: nil, fromParent: true))
        #expect(Stopper.refusal(app) != nil)
    }
    @Test func onlyUnchangedCommandsAreRepeated() {
        func ok(_ a: [String], _ path: String = "/opt/homebrew/bin/node") -> Bool { Launch.isRepeatable(a, path: path) }
        #expect(ok(["node", "server.js"]) && ok(["/bin/sh", "-c", "cd x && npm run dev"], "/bin/sh") && ok(["./my-server"], "/x/my-server"))
        #expect(ok(["/Users/me/My App/venv/bin/python", "app.py"], "/x/python3"))
        #expect(!ok(["npm run dev", "", "", ""]) && !ok(["npm run dev"]) && !ok(["next-server (v16.5.3)", ""]) && !ok(["vite"]) && !ok([]))
        #expect(!ok(["/bin/zsh", "-c", "source /Users/me/.claude/shell-snapshots/a.sh && npm run dev"], "/bin/zsh"))
    }
    @Test func rawArgumentsKeepEmptyOnes() throws {
        let b: [UInt8] = [3, 0, 0, 0] + Array("/bin/node\0\0\0node\0\0a b\0A=1\0B=x y\0\0ptr_munge=\0".utf8)
        let r = try #require(ProcessReader.parseRawArguments(b))
        #expect(r.args == ["node", "", "a b"] && r.environment == ["A=1", "B=x y"])
        #expect(ProcessReader.parseRawArguments([9, 0, 0, 0, 65]) == nil && ProcessReader.parseRawArguments([1]) == nil)
    }
    @Test func markersNeedClearEvidence() {
        #expect(detect([zsh]) == nil)
        #expect(detect([], .init(termProgram: "vscode")) == nil) // VS Code or Cursor? Unknown.
        #expect(detect([], .init(bundleID: "com.anthropic.claudefordesktop")) == nil)
        #expect(detect([], .init(termProgram: "vscode", bundleID: "com.todesktop.230313mzl4w4u92"))?.tool == .cursor)
        #expect(detect([], .init(termProgram: "vscode", bundleID: "com.microsoft.VSCode"))?.tool == .vscode)
        #expect(detect([], .init(claudeCode: true))?.tool == .claude)
    }
    @Test func claudePIDMustStillBeClaude() {
        let m = EnvMarkers(claudeCode: true, claudePID: 30)
        #expect(detect([], m) { _ in claude }?.session == claude.identity)
        let reused = proc(30, "/usr/bin/vim"), later = proc(30, "/x/claude", start: 9000)
        #expect(detect([], m) { _ in reused }?.session != reused.identity)
        #expect(detect([], m) { _ in later }?.session != later.identity)
    }
    func resolve(_ d: DetectedOrigin?, _ s: OriginRecord?, alive: Bool) -> Origin {
        OriginStore.resolve(detected: d, stored: s, process: server, isAlive: { _ in alive }).origin
    }
    @Test func remembersAfterSessionCloses() {
        let r = OriginRecord(process: server, tool: .claude, session: claude.identity)
        #expect(resolve(nil, r, alive: true).label == "Claude")
        #expect(resolve(nil, r, alive: false).label == "Claude (session closed)")
        #expect(resolve(nil, nil, alive: true).label == "Unknown")
    }
    @Test func reusedPIDGetsNoOldOrigin() {
        let old = OriginRecord(process: id(50, 1), tool: .claude, session: nil)
        #expect(resolve(nil, old, alive: true) == .unknown)
        let t = TempDir(), store = OriginStore(file: URL(fileURLWithPath: t.path + "/o.json"))
        store.merge([old], isAlive: { _ in true })
        #expect(store.load()[id(50, 1)] == old && store.load()[server] == nil)
        store.merge([], isAlive: { _ in false })
        #expect(store.load().isEmpty)
    }
    @Test func environmentParsingKeepsOnlyMarkers() throws {
        var b: [UInt8] = [2, 0, 0, 0]
        b += Array("/bin/node\0\0\0\0node\0a b.js\0SECRET_TOKEN=abc\0CLAUDECODE=1\0CLAUDE_PID=77\0TERM_PROGRAM=vscode\0".utf8)
        let r = try #require(ProcessReader.parseProcArgs(b))
        #expect(r.args == ["node", "a b.js"])
        #expect(r.markers == EnvMarkers(claudeCode: true, claudePID: 77, termProgram: "vscode"))
        #expect(!String(describing: r).contains("abc"))
        #expect(ProcessReader.parseProcArgs([9, 0, 0, 0, 65]) != nil && ProcessReader.parseProcArgs([1]) == nil)
    }
}

@Suite struct ClassifierTests {
    func kind(_ port: Int, _ p: ProcessSummary, project: Bool = false) -> Kind { Classifier.classify(port: port, process: p, myUID: getuid(), hasProject: project).0 }
    @Test func kinds() {
        #expect(kind(5000, proc(9, "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter")) == .airplay)
        #expect(kind(5000, proc(9, "/System/Library/CoreServices/AirPlay Receiver.app/Contents/MacOS/AirPlay Receiver")) == .airplay)
        #expect(kind(5000, proc(9, "/opt/homebrew/bin/node"), project: true) == .dev)
        #expect(kind(3000, proc(9, "/opt/homebrew/bin/node", uid: 0)) == .system)
        #expect(kind(5432, proc(9, "/opt/homebrew/opt/postgresql@16/bin/postgres")) == .database)
        #expect(kind(80, proc(9, "/Applications/Docker.app/Contents/MacOS/com.docker.backend")) == .docker)
        #expect(kind(1, proc(9, "/usr/libexec/rapportd"), project: true) == .system)
        #expect(kind(1, proc(9, "/Applications/Spotify.app/Contents/MacOS/Spotify")) == .app)
        #expect(kind(1, proc(9, "/opt/homebrew/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python")) == .dev)
        #expect(kind(1, proc(9, "/x/claude"), project: true) == .session)
    }
    @Test func brewFormula() {
        #expect(Brew.formula(path: "/opt/homebrew/opt/postgresql@16/bin/postgres") == "postgresql@16")
        #expect(Brew.formula(path: "/opt/homebrew/Cellar/redis/8.0/bin/redis-server") == "redis")
        #expect(Brew.formula(path: "/usr/bin/redis") == nil)
    }
    @Test func dockerPorts() {
        #expect(Docker.hostPorts("0.0.0.0:8080->80/tcp, [::]:3000-3001->3000-3001/tcp, 5432/tcp, 0.0.0.0:53->53/udp") == [8080, 3000, 3001])
        let c = Docker.parse(#"{"ID":"abc","Names":"web","Image":"nginx","Ports":"0.0.0.0:8080->80/tcp"}"# + "\nnot json\n")
        #expect(c == [8080: Container(id: "abc", name: "web", image: "nginx")])
    }
    @Test func cleansTerminalCodes() { #expect(!Format.clean("a\u{1b}[31mb\nc\u{202e}").unicodeScalars.contains { $0.value == 0x1b || $0.value == 0x202e || $0.value == 10 }) }
}

/// Opens a real listening socket in this test process.
func listen4(_ port: UInt16 = 0) -> (fd: Int32, port: Int) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, len); _ = listen(fd, 1); _ = getsockname(fd, $0, &len) } }
    return (fd, Int(UInt16(bigEndian: a.sin_port)))
}

final class Signals: @unchecked Sendable { var sent: [Int32] = [] }

@Suite(.serialized) struct SafetyTests {
    @Test func probeSeesLoopbackListener() {
        let l = listen4()
        #expect(PortProbe.test(l.port) == .inUse)
        #expect(PortProbe.nextFree(from: l.port, occupied: []) != l.port)
        close(l.fd)
        #expect(PortProbe.test(l.port) == .free)
    }
    func setup() throws -> (Process, Int, PortScanner, Signals, Stopper) {
        let l = listen4(); close(l.fd)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/nc"); p.arguments = ["-l", "127.0.0.1", "\(l.port)"]
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let scanner = PortScanner(store: OriginStore(file: URL(fileURLWithPath: NSTemporaryDirectory() + "/pp-test-\(UUID()).json")))
        for _ in 0..<40 { if try !scanner.sockets(port: l.port).isEmpty { break }; usleep(50_000) }
        let s = Signals()
        return (p, l.port, scanner, s, Stopper(scanner: scanner) { pid, _ in s.sent.append(pid); return 0 })
    }
    func listener(_ p: ProcessSummary, _ port: Int, _ kind: Kind = .dev) -> Listener {
        Listener(port: port, process: p, addresses: ["127.0.0.1"], kind: kind, origin: .unknown, workers: [], conflict: false)
    }
    @Test func signalsOnlyTheVerifiedProcess() throws {
        let (p, port, _, signals, stopper) = try setup(); defer { p.terminate() }
        let real = try #require(ProcessReader.summary(p.processIdentifier))
        let reused = ProcessSummary(identity: .init(pid: real.pid, startSec: real.identity.startSec - 60, startUsec: 0), ppid: real.ppid, uid: real.uid, path: real.path, args: real.args)
        #expect(throws: StopError.self) { try stopper.stop(stopper.plan(listener(reused, port))) }           // other start time
        #expect(throws: StopError.self) { try stopper.stop(stopper.plan(listener(real, port + 1))) }         // not on that port
        #expect(throws: StopError.self) { try stopper.stop(stopper.plan(listener(reused, port)), force: true) }
        for k in [Kind.system, .airplay, .session, .app, .docker] {
            #expect(throws: StopError.self) { try stopper.stop(stopper.plan(listener(real, port, k))) }
        }
        #expect(signals.sent.isEmpty)
        // The fake signal does nothing, so the port must be reported as still in use.
        guard case .stillRunning = try stopper.stop(stopper.plan(listener(real, port)), grace: 0.3) else { Issue.record("expected stillRunning"); return }
        #expect(signals.sent == [real.pid])
    }
    @Test func neverStopsSessionsOrItself() throws {
        #expect(Stopper.refusal(proc(1, "/sbin/launchd", uid: 0)) != nil)
        #expect(Stopper.refusal(proc(99999, "/x/claude")) != nil)
        #expect(Stopper.refusal(proc(99999, "/bin/zsh", ["-zsh"])) != nil)
        #expect(Stopper.refusal(proc(99999, "/bin/bash", ["bash", "run.sh"])) == nil)
        #expect(Stopper.refusal(proc(99999, "/x/node", uid: 0)) != nil)
        #expect(Stopper.refusal(try #require(ProcessReader.summary(getpid()))) != nil)
        #expect(Stopper.refusal(try #require(ProcessReader.summary(getppid()))) != nil)
    }
    @Test(arguments: [(["node", "/a b/node_modules/.bin/nodemon", "./src/server.ts"], "nodemon"), (["node", "/x/nodemon/bin/nodemon.js"], "nodemon"),
                      (["node", "--watch", "s.js"], "node --watch"), (["node", "--watch-path=./src", "s.js"], "node --watch-path"), (["node", "--watch-path", "src", "s.js"], "node --watch-path"), (["node", "/x/.bin/tsx", "watch", "s.ts"], "tsx watch"), (["node", "supervisor.js"], "node")])
    func namesWatchers(_ args: [String], _ name: String) { #expect(Watcher(process: proc(9, "/x/node", args), willStop: []).name == name) }
    @Test func parentsStopAtTheSession() {
        let chain = [proc(9, "/x/node", ["node", "nodemon"]), proc(8, "/bin/zsh", ["-zsh"]), proc(7, "/x/sh", ["sh", "y"])]
        #expect(Stopper.ownParents(chain).map(\.pid) == [9])
        #expect(Stopper.isKnownWatcher(proc(9, "/x/node", ["node", "/p/node_modules/.bin/nodemon", "a.js"])))
        #expect(Stopper.isKnownWatcher(proc(9, "/x/node", ["node", "--watch-path=./src", "-r", "ts-node/register", "./src/server.ts"])))
        #expect(!Stopper.isKnownWatcher(proc(9, "/x/node", ["node", "server.js", "--watchful"])))
        #expect(!Stopper.isKnownWatcher(proc(9, "/x/node", ["node", "server.js"])))
    }
}

@Suite struct GroupTests {
    @Test func splitsCommandsWithoutAShell() throws {
        #expect(try CommandWords.split("npm run  dev -- --name 'a b' \"c d\" e\\ f ''") == ["npm", "run", "dev", "--", "--name", "a b", "c d", "e f", ""])
        for bad in ["npm run dev && rm x", "a | b", "a; b", "echo $HOME", "echo `id`", "a > b", "echo \"$(id)\"", "a 'b", "a &"] {
            #expect(throws: StopError.self, "\(bad)") { try CommandWords.split(bad) }
        }
        #expect(try CommandWords.split("echo '$x;'") == ["echo", "$x;"])
        #expect(try CommandWords.split("URL=http://a?b=1&c=2 PW=a$b", plain: true) == ["URL=http://a?b=1&c=2", "PW=a$b"])
        let words = ["A=it's $5; ok", "", "b c", "plain"]
        #expect(try CommandWords.split(CommandWords.join(words), plain: true) == words)
        #expect(CommandWords.isSetting("A_1=x") && !CommandWords.isSetting("--a=x") && !CommandWords.isSetting("1A=x"))
    }
    @Test func findsProjectsAndPorts() throws {
        let t = TempDir()
        func project(_ n: String, _ script: String, _ more: [String: String] = [:]) {
            t.file("\(n)/package.json", #"{"name":"x","scripts":{"\#(n.hasSuffix("web") ? "dev" : "start:dev")":"\#(script)"}}"#)
            for (f, c) in more { t.file("\(n)/\(f)", c) }
        }
        project("shop-api-one", "nodemon a.ts", [".env": "SECRET=5432\nXPORT=1111\n#PORT=2222\nPORT=9001\nDB_PORT=5432\n"])
        project("shop-api-two", "nodemon a.ts", [".env": "export PORT = \"9002\"\n", ".env.local": "PORT=9102"])
        project("shop-api-three", "nodemon a.ts"); project("shop-api-four", "nodemon a.ts")
        project("web", "next dev"); project("admin-web", "next dev -p 3005", [".env": "PORT=1234", "pnpm-lock.yaml": ""])
        t.dir("notes"); t.file("library/package.json", #"{"name":"l","scripts":{"build":"x"}}"#)
        let found = Dictionary(uniqueKeysWithValues: ProjectFinder.projects(in: t.path).map { ($0.folderName, $0) })
        #expect(found.count == 6 && found["notes"] == nil && found["library"] == nil)
        #expect(found["shop-api-one"]?.port == 9001 && found["shop-api-one"]?.name == "one" && found["shop-api-one"]?.command == "npm run start:dev")
        #expect(found["shop-api-two"]?.port == 9102 && found["shop-api-three"]?.port == nil)
        #expect(found["web"]?.port == 3000 && found["web"]?.fixedPort == false)
        #expect(found["admin-web"]?.port == 3005 && found["admin-web"]?.fixedPort == true && found["admin-web"]?.command == "pnpm run dev")
    }
    @Test func buildsTheStart() throws {
        let t = TempDir(); t.dir("p")
        let s = GroupServer(port: 4100, name: "p", folder: t.path + "/p", command: "MODE=x sh run.sh 'a b'", settings: ["PORT_NAME=y z"])
        let l = try s.launch(environment: ["PATH=/nowhere:/bin", "PORT=1", "KEEP=1"])
        #expect(l.path == "/bin/sh" && l.args == ["sh", "run.sh", "a b"] && l.folder == t.path + "/p" && l.port == 4100)
        #expect(Set(l.environment) == ["PATH=/nowhere:/bin", "PORT=4100", "KEEP=1", "MODE=x", "PORT_NAME=y z"])
        #expect(throws: StopError.self) { try GroupServer(port: 1, name: "", folder: t.path, command: "no-such-program").launch(environment: ["PATH=/bin"]) }
    }
    @Test func showsTheReasonOfACrash() {
        let trace = (1...12).map { "    at Module.x (node:internal:\($0))\n" }.joined()
        let out = Launch.readable("> dev\n\u{1B}[31mnode:internal/loader:1\u{1B}[0m\n  throw err;\n  ^\n\nError: Cannot find module 'x'\n\(trace) {\n  code: 'MODULE_NOT_FOUND'\n}\n\nNode.js v24\n")
        #expect(out.contains("Error: Cannot find module 'x'") && !out.contains("at Module") && !out.contains("\u{1B}"))
    }
    @Test func matchesFolderAndPort() {
        let s = GroupServer(port: 3000, name: "a", folder: "/x/shop", command: "a")
        func l(_ port: Int, _ folder: String, _ kind: Kind = .dev) -> Listener { Listener(port: port, process: proc(5, "/x/node"), addresses: [], kind: kind, folder: folder, origin: .unknown, workers: [], conflict: false) }
        #expect(s.matches(l(3000, "/x/shop")) && s.matches(l(3000, "/x/shop/apps/web")))
        #expect(!s.matches(l(3001, "/x/shop")) && !s.matches(l(3000, "/x/shop-two")) && !s.matches(l(3000, "/x/shop", .database)))
    }
    @Test func readsTheShellEnvironment() {
        #expect(LoginShell.parse("Welcome A=1\n\(LoginShell.mark)PATH=/a:/b\0X=1\n2\0CLAUDECODE=1\0PWD=/x\0") == ["PATH=/a:/b", "X=1\n2"])
        #expect(LoginShell.parse("PATH=/a\0") == nil && LoginShell.parse(LoginShell.mark + "X=1\0") == nil)
    }
    @Test func ownFilesAreClosedToOtherAccounts() throws {
        let t = TempDir(), folder = t.dir("PortCaptain"), file = URL(fileURLWithPath: folder + "/origins.json")
        func mode(_ p: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int }
        chmod(folder, 0o755)
        OriginStore(file: file).merge([OriginRecord(process: id(5), tool: .terminal, session: nil)], isAlive: { _ in true })
        #expect(try mode(folder) == 0o700 && mode(file.path) == 0o600)
    }
    @Test func savesPrivatelyAndKeepsUnreadableFiles() throws {
        let t = TempDir(), file = URL(fileURLWithPath: t.path + "/a/groups.json"), store = GroupStore(file: file)
        #expect(try store.load().isEmpty)
        let g = ServerGroup(name: "Kitchen", servers: [GroupServer(port: 1, name: "n", folder: "/f", command: "c", settings: ["K=v"])])
        try store.save([]); try store.save([g])
        #expect(try store.load() == [g])
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        try "{broken".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: StopError.self) { try store.load() }
        let files = try FileManager.default.contentsOfDirectory(atPath: t.path + "/a")
        #expect(files.count == 1 && files[0].contains("unreadable"))
    }
}

@Suite struct EnvFileTests {
    @Test func listsNamesWithoutReading() {
        let t = TempDir()
        for f in [".env", ".env.local", ".env.example", ".env.staging", ".envrc", "env", ".env.development", ".env.sample.local"] { t.file("shop/web/\(f)", "SECRET=x") }
        t.dir("shop/web/.env.folder"); t.file("shop/.env", "ROOT=1")
        // Nobody can read these any more, and they are still listed: the contents are never needed.
        for f in [".env", ".env.local"] { chmod(t.path + "/shop/web/" + f, 0) }
        let all = EnvFile.list(t.path + "/shop/web", root: t.path + "/shop")
        #expect(all.map(\.name) == [".env.local", ".env.development", ".env", ".env.example", ".env.sample.local", ".env.staging", ".env"])
        #expect(all.filter(\.isExample).map(\.name) == [".env.example", ".env.sample.local"])
        #expect(all.last?.path == t.path + "/shop/.env")
        #expect(EnvFile.list(t.path + "/shop", root: t.path + "/shop").count == 1 && EnvFile.list(t.path + "/none").isEmpty)
    }
    @Test func noticesChangesAfterTheStart() {
        let t = TempDir(); t.file("p/.env"); t.file("p/.env.staging"); t.file("p/.env.example")
        func l(_ ago: Double, _ args: [String] = ["node", "server.js"], _ kind: Kind = .dev) -> Listener {
            Listener(port: 1, process: proc(5, "/x/node", args, start: Int64(Date().timeIntervalSince1970 - ago)), addresses: [], kind: kind, folder: t.path + "/p", origin: .unknown, workers: [], conflict: false)
        }
        #expect(EnvFile.changed(since: l(60)) == [".env"])
        #expect(EnvFile.changed(since: l(-60)).isEmpty && EnvFile.changed(since: l(60, ["node"], .database)).isEmpty)
        for args in [["next-server (v15.1.0)"], ["node", "/p/node_modules/.bin/next", "dev"], ["node", "/p/node_modules/vite/bin/vite.js"]] { #expect(EnvFile.changed(since: l(60, args)).isEmpty) }
        #expect(EnvFile.changed(since: l(60, ["node", "/p/nextcloud/server.js"])) == [".env"])
    }
}
