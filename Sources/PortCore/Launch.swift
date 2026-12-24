import Darwin
import Foundation

/// How a server was started, read from the running processes just before a stop, so it can be started again.
/// The environment may hold passwords. It stays in memory, is never saved, and never appears in printed values.
public struct Launch: Sendable, CustomStringConvertible, CustomReflectable {
    public let port: Int
    /// The outermost process that belongs to this server alone, for example the shell that ran "npm run dev"
    let process: ProcessIdentity
    let path: String
    let args: [String]
    public let folder: String
    let environment: [String]

    public var command: String { args.joined(separator: " ") }
    public var description: String { "Launch(port: \(port), command: \(command))" }
    public var customMirror: Mirror { Mirror(self, children: ["port": port, "command": command]) }

    init(port: Int, process: ProcessIdentity, path: String, args: [String], folder: String, environment: [String]) {
        self.port = port; self.process = process; self.path = path; self.args = args; self.folder = folder; self.environment = environment
    }
    /// For pictures of the window. Has no program to run.
    public init(sample args: [String], folder: String, port: Int) {
        self.init(port: port, process: ProcessIdentity(pid: 0, startSec: 0, startUsec: 0), path: "", args: args, folder: folder, environment: [])
    }

    // MARK: reading

    /// nil if the original command can't be repeated with certainty.
    static func capture(_ l: Listener, ancestors: [ProcessSummary]) -> Launch? {
        guard l.kind == .dev else { return nil }
        var best: Launch?, environment: [String] = [], child = l.pid
        for (i, p) in ([l.process] + Stopper.ownParents(ancestors)).enumerated() {
            // A parent with other children, such as one that runs several servers, would start those a second time.
            if i > 0, ProcessReader.descendants(of: p.pid).filter({ $0.ppid == p.pid }).map(\.pid) != [child] { break }
            child = p.pid
            guard let raw = ProcessReader.rawArguments(p.pid) else { continue }
            // macOS hides the environment of its own programs such as /bin/sh. Their child inherited it.
            if !raw.environment.isEmpty { environment = raw.environment }
            guard !environment.isEmpty, isRepeatable(raw.args, path: p.path), let folder = ProcessReader.folder(p.pid) else { continue }
            best = Launch(port: l.port, process: p.identity, path: p.path, args: raw.args, folder: folder, environment: environment)
        }
        return best
    }

    /// Programs such as npm and next replace their arguments with a title ("npm run dev"), which can't be run.
    static func isRepeatable(_ args: [String], path: String) -> Bool {
        guard let first = args.first, !first.isEmpty, args.last != "" else { return false }
        if first.contains(" "), !first.hasPrefix("/") { return false }
        // An interpreter without a script is a replaced title too.
        if args.count == 1, Classifier.isRuntime(path) { return false }
        // Wraps the command in temporary files that are gone once the session ends.
        return !args.contains { $0.contains("/.claude/shell-snapshots/") }
    }

    // MARK: starting

    public enum Outcome: Sendable {
        case running
        /// Started, but nothing listens on the port yet
        case waiting
        /// Started, but it listens on this port instead
        case otherPort(Int)
        case ended(lastOutput: String)
    }

    public static var logFolder: String { NSHomeDirectory() + "/Library/Logs/PortCaptain" }
    public var logFile: String { "\(Self.logFolder)/port-\(port).log" }

    /// Runs the same program with the same arguments, folder and environment, and waits for the port. Blocks.
    public func start(scanner: PortScanner, timeout: TimeInterval = 20, started: (ProcessIdentity) -> Void = { _ in }) throws -> Outcome {
        // Wrappers such as npm need a moment to end after their server did.
        let patience = Date().addingTimeInterval(5)
        while ProcessReader.isAlive(process), Date() < patience { usleep(100_000) }
        if let old = ProcessReader.summary(process.pid), old.identity == process {
            let message = "Not started: part of the old command is still running (PID \(process.pid))."
            throw Stopper.makeWatcher(old).map { StopError.leftover(message, $0) } ?? StopError.changed(message)
        }
        guard try scanner.sockets(port: port).isEmpty, PortProbe.test(port) != .inUse else { throw StopError.changed("Not started: port \(port) is used by something else now.") }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { throw StopError.failed("Not started: the folder \(Format.path(folder)) no longer exists.") }

        let pid = try spawn()
        if let id = ProcessReader.identity(pid) { started(id) }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let owners = Set(try scanner.sockets(port: port).map(\.pid))
            // The server gets its own session, so everything it starts can be recognised.
            if owners.contains(where: { getsid($0) == pid }) { return .running }
            if !owners.isEmpty { throw StopError.changed("Port \(port) was taken by another process while the server was starting.") }
            if ProcessReader.identity(pid) == nil { return .ended(lastOutput: lastOutput()) }
            usleep(300_000)
        }
        let others = Set(try scanner.sockets().filter { getsid($0.pid) == pid }.map(\.port)).filter { !(9229...9240).contains($0) }
        if let p = others.min() { return .otherPort(p) }
        return .waiting
    }

    private func spawn() throws -> Int32 {
        try PrivateFolder.make(Self.logFolder)
        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&files); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&files, 1, logFile, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&files, 1, 2)
        posix_spawn_file_actions_addchdir_np(&files, folder)
        // Own session, so the server keeps running when PortCaptain quits; normal signals; no other open files.
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all); posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(0x0400 /* SETSID */ | 0x4000 /* CLOEXEC_DEFAULT */ | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var argv = args.map { strdup($0) } + [nil], env = environment.map { strdup($0) } + [nil]
        defer { (argv + env).forEach { free($0) } }
        var pid: Int32 = 0
        let rc = posix_spawn(&pid, path, &files, &attributes, &argv, &env)
        guard rc == 0 else { throw StopError.failed("Could not start \((path as NSString).lastPathComponent): \(String(cString: strerror(rc)))") }
        let child = pid
        Thread.detachNewThread { var status: Int32 = 0; while waitpid(child, &status, 0) == -1, errno == EINTR {} }
        return pid
    }

    /// The last lines without colors and stack traces: a crash prints the reason first and then many lines of "at …".
    static func readable(_ output: String) -> String {
        output.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline).filter { l in
                let t = l.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && !t.hasPrefix("at ") && t != "^"
            }.suffix(8).joined(separator: "\n")
    }

    public func lastOutput() -> String {
        guard let d = FileManager.default.contents(atPath: logFile) else { return "" }
        return Self.readable(String(decoding: d.suffix(16_000), as: UTF8.self))
    }
}

extension ProcessReader {
    /// Arguments exactly as they are, including empty ones, plus the environment. Only for starting a server again.
    static func rawArguments(_ pid: Int32) -> (args: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        return parseRawArguments(Array(buf.prefix(size)))
    }

    static func parseRawArguments(_ buf: [UInt8]) -> (args: [String], environment: [String])? {
        guard buf.count > 4 else { return nil }
        let argc = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        guard argc > 0, argc < 100_000 else { return nil }
        var rest = buf[4...]
        rest = rest.drop { $0 != 0 }.drop { $0 == 0 }
        let words = rest.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard words.count >= argc else { return nil }
        // Apple's own values follow the environment after an empty entry.
        return (Array(words.prefix(argc)), Array(words.dropFirst(argc).drop { $0.isEmpty }.prefix { !$0.isEmpty }.filter { $0.contains("=") }))
    }

    static func folder(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }
}
