import Darwin
import Foundation

/// Projects that belong together, such as all services of one product, to start and stop at once.
public struct ServerGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var servers: [GroupServer]
    public init(id: UUID = UUID(), name: String, servers: [GroupServer]) { self.id = id; self.name = name; self.servers = servers }
}

public struct GroupServer: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var port: Int
    public var name: String
    public var folder: String
    /// One program with its arguments, such as "npm run dev". Never handed to a shell.
    public var command: String
    /// Extra environment values, "KEY=value"
    public var settings: [String]
    public init(id: UUID = UUID(), port: Int, name: String, folder: String, command: String, settings: [String] = []) {
        self.id = id; self.port = port; self.name = name; self.folder = folder; self.command = command; self.settings = settings
    }

    /// The same project on the same port, also as part of another group
    public func isSame(_ o: GroupServer) -> Bool { port == o.port && folder == o.folder }
    /// Whether this running server is the one described here. The port alone is not enough.
    public func matches(_ l: Listener) -> Bool {
        guard l.kind == .dev, l.port == port else { return false }
        return [l.project?.folder, l.folder].contains { $0 == folder || $0?.hasPrefix(folder + "/") == true }
    }

    /// - Parameter previous: what an earlier start left behind. If it still runs, the start is refused.
    public func launch(environment: [String], previous: ProcessIdentity? = nil) throws -> Launch {
        var words = try CommandWords.split(command), extra = settings
        while let w = words.first, CommandWords.isSetting(w) { extra.append(w); words.removeFirst() }
        guard let program = words.first else { throw StopError.failed("No command to run.") }
        var values: [String: String] = [:]
        // Most tools read the port from PORT, and values from here win over those in .env files.
        for v in environment + ["PORT=\(port)"] + extra {
            guard let eq = v.firstIndex(of: "=") else { continue }
            values[String(v[..<eq])] = String(v[v.index(after: eq)...])
        }
        guard let path = Self.find(program, folder: folder, search: values["PATH"] ?? "") else {
            throw StopError.failed("\"\(program)\" was not found. It has to be in the folder or in your shell's PATH.")
        }
        return Launch(port: port, process: previous ?? ProcessIdentity(pid: 0, startSec: 0, startUsec: 0), path: path, args: words, folder: folder,
                      environment: values.map { "\($0.key)=\($0.value)" }.sorted())
    }

    private static func find(_ program: String, folder: String, search: String) -> String? {
        let candidates = program.hasPrefix("/") ? [program] : program.contains("/") ? [folder + "/" + program]
            : ([folder + "/node_modules/.bin"] + search.split(separator: ":").map(String.init)).map { $0 + "/" + program }
        return candidates.first { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && !d.boolValue && FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Splits a typed command into words the way a shell would, without running a shell.
public enum CommandWords {
    /// - Parameter plain: false for a command, where characters with a meaning in a shell are refused instead of being passed on silently
    public static func split(_ s: String, plain: Bool = false) throws -> [String] {
        var words: [String] = [], word: String?, quote: Character?, escaped = false
        for c in s {
            if escaped { word = (word ?? "") + String(c); escaped = false; continue }
            if !plain, quote != "'", "$`".contains(c) || (quote == nil && "|&;<>()".contains(c)) {
                throw StopError.failed("\"\(c)\" doesn't work here. Put a longer command in a script, for example in package.json, and run that.")
            }
            if c == "\\", quote != "'" { escaped = true; word = word ?? "" }
            else if let q = quote { if c == q { quote = nil } else { word! += String(c) } }
            else if c == "\"" || c == "'" { quote = c; word = word ?? "" }
            else if c.isWhitespace { if let w = word { words.append(w); word = nil } }
            else { word = (word ?? "") + String(c) }
        }
        guard quote == nil, !escaped else { throw StopError.failed("A quotation mark is not closed.") }
        return words + (word.map { [$0] } ?? [])
    }
    public static func join(_ words: [String]) -> String {
        words.map { w in
            !w.isEmpty && w.allSatisfy { $0.isLetter || $0.isNumber || "-_./:=@,+%".contains($0) } ? w : "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }
    public static func isSetting(_ w: String) -> Bool { w.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil }
}

/// The environment a new terminal window would have. An app started by macOS doesn't know the PATH set in a shell profile.
public enum LoginShell {
    static let mark = "--portcaptain-environment--"
    public static func environment() -> [String] {
        let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
        for options in [["-l", "-i", "-c"], ["-l", "-c"]] {
            if let r = try? Exec.run(shell, options + ["printf '%s' \(mark); /usr/bin/env -0"], timeout: 8), !r.timedOut, let found = parse(r.out) { return found }
        }
        var own = ProcessInfo.processInfo.environment
        own["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", own["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        return clean(own.map { "\($0.key)=\($0.value)" })
    }
    /// Profiles may print text of their own, so only what follows the mark counts.
    static func parse(_ out: String) -> [String]? {
        guard let start = out.range(of: mark, options: .backwards)?.upperBound else { return nil }
        let all = out[start...].split(separator: "\0").map(String.init).filter(CommandWords.isSetting)
        return all.contains { $0.hasPrefix("PATH=") } ? clean(all) : nil
    }
    /// Without values that describe the shell itself or the program that opened it
    static func clean(_ e: [String]) -> [String] {
        let drop = ["_", "SHLVL", "PWD", "OLDPWD", "CLAUDECODE", "CLAUDE_PID", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "__CFBundleIdentifier", "PORT"]
        return e.filter { v in !drop.contains { v.hasPrefix($0 + "=") } }
    }
}

/// Saves groups on this Mac, readable only by the user: settings may hold secrets.
public struct GroupStore: Sendable {
    let file: URL
    public init(file: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/PortCaptain/groups.json")) { self.file = file }
    private struct Content: Codable { var version = 1; var groups: [ServerGroup] }

    /// A file that can't be read is set aside, never overwritten.
    public func load() throws -> [ServerGroup] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do { return try JSONDecoder().decode(Content.self, from: Data(contentsOf: file)).groups }
        catch {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: file, to: aside)
            throw StopError.failed("Your groups could not be read. The file was kept as \(aside.lastPathComponent).")
        }
    }
    public func save(_ groups: [ServerGroup]) throws {
        let fm = FileManager.default, folder = file.deletingLastPathComponent()
        try PrivateFolder.make(folder.path)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Private from the start, then moved into place in one step.
        let temp = folder.appendingPathComponent(".groups-\(UUID()).json")
        guard fm.createFile(atPath: temp.path, contents: try e.encode(Content(groups: groups)), attributes: [.posixPermissions: 0o600]) else { throw StopError.failed("The groups could not be saved.") }
        guard rename(temp.path, file.path) == 0 else { let why = String(cString: strerror(errno)); try? fm.removeItem(at: temp); throw StopError.failed("The groups could not be saved: \(why)") }
    }
}

/// What a project's own files say about how to run it
public struct ProjectSuggestion: Hashable, Identifiable, Sendable {
    public var id: String { folder }
    public let folder: String
    public let name: String
    public let command: String
    public let port: Int?
    public let source: String?
    /// The start command sets the port itself, so another one can't be given from outside.
    public let fixedPort: Bool
    public var folderName: String { (folder as NSString).lastPathComponent }
}

public enum ProjectFinder {
    static let scripts = ["dev", "start:dev", "develop", "serve", "start"]
    static let frameworks = [("next", 3000), ("nuxt", 3000), ("react-scripts", 3000), ("vite", 5173), ("astro", 4321), ("ng serve", 4200)]

    /// The projects directly inside a folder
    public static func projects(in root: String) -> [ProjectSuggestion] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        return names.compactMap { suggestion(ProjectDetector.canonical(root + "/" + $0), name: shortName($0, among: names)) }
    }

    /// "seed-catalog" for "garden-parts-seed-catalog", when at least three more folders start with "garden-parts-"
    static func shortName(_ name: String, among all: [String]) -> String {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        for n in stride(from: parts.count - 1, to: 0, by: -1) {
            let prefix = parts.prefix(n).joined(separator: "-") + "-"
            if all.filter({ $0 != name && $0.hasPrefix(prefix) }).count >= 3 { return String(name.dropFirst(prefix.count)) }
        }
        return name
    }

    static func packageScripts(_ folder: String) -> [String: String]? {
        guard let d = FileManager.default.contents(atPath: folder + "/package.json") else { return nil }
        return ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["scripts"] as? [String: String]
    }

    public static func suggestion(_ folder: String, name: String? = nil) -> ProjectSuggestion? {
        guard let all = packageScripts(folder), let script = scripts.first(where: { all[$0] != nil }) else { return nil }
        let (port, source, fixed) = port(folder, script: all[script]!)
        return ProjectSuggestion(folder: folder, name: name ?? (folder as NSString).lastPathComponent, command: "\(manager(folder)) run \(script)", port: port, source: source, fixedPort: fixed)
    }

    static func manager(_ folder: String) -> String {
        let files = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")]
        return files.first { FileManager.default.fileExists(atPath: folder + "/" + $0.0) }?.1 ?? "npm"
    }

    static func port(_ folder: String, script: String) -> (Int?, String?, Bool) {
        if let p = number(in: script, after: #"(?:--port|-p)[ =]+|(?:^|\s)PORT="#) { return (p, "its start command", true) }
        for f in [".env.development.local", ".env.local", ".env.development", ".env"] {
            // Only the port is taken from these files.
            guard let d = FileManager.default.contents(atPath: folder + "/" + f), d.count < 1_000_000 else { continue }
            if let p = number(in: String(decoding: d, as: UTF8.self), after: #"^[ \t]*(?:export[ \t]+)?PORT[ \t]*=[ \t]*["']?"#) { return (p, "its \(f) file", false) }
        }
        let words = " " + script + " "
        if let f = frameworks.first(where: { words.contains(" \($0.0) ") }) { return (f.1, "the default of \(f.0)", false) }
        return (nil, nil, false)
    }

    private static func number(in text: String, after pattern: String) -> Int? {
        guard let r = try? NSRegularExpression(pattern: "(?:\(pattern))(\\d{2,5})\\b", options: .anchorsMatchLines),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let g = Range(m.range(at: 1), in: text),
              let p = Int(text[g]), (1...65535).contains(p) else { return nil }
        return p
    }

    /// A running server as part of a group. Its environment is not taken over, because it may hold secrets.
    public static func server(from l: Listener, among names: [String] = []) -> GroupServer? {
        guard l.kind == .dev, let folder = l.project?.folder ?? l.folder else { return nil }
        let name = (folder as NSString).lastPathComponent, found = suggestion(folder), all = packageScripts(folder) ?? [:]
        var command: String?
        // npm and similar tools show the script they run as their title: "npm run dev --port 3000"
        for p in [l.process] + ProcessReader.ancestors(of: l.pid) {
            let w = p.args.joined(separator: " ").split(separator: " ").map(String.init)
            if w.count >= 3, ["npm", "pnpm", "yarn", "bun"].contains(w[0]), w[1] == "run", all[w[2]] != nil { command = "\(w[0]) run \(w[2])"; break }
        }
        return GroupServer(port: l.port, name: shortName(name, among: names), folder: folder, command: command ?? found?.command ?? CommandWords.join(l.process.args))
    }
}
