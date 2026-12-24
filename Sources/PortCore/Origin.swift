import Foundation

public enum Tool: String, Codable, Sendable {
    case claude = "Claude", grok = "Grok", vscode = "VS Code", cursor = "Cursor", terminal = "Terminal"
    case codex = "Codex", gemini = "Gemini", copilot = "Copilot", opencode = "OpenCode", aider = "Aider"
    case windsurf = "Windsurf", zed = "Zed", jetbrains = "JetBrains"
    /// Started again from this app
    case portcaptain = "PortCaptain"

    var isAgent: Bool { [.claude, .grok, .codex, .gemini, .copilot, .opencode, .aider].contains(self) }
}

public struct Origin: Hashable, Codable, Sendable {
    public var tool: Tool?
    /// true: the session that started the server has ended. nil: can't tell.
    public var sessionClosed: Bool?
    public var label: String {
        guard let tool else { return "Unknown" }
        return sessionClosed == true ? "\(tool.rawValue) (session closed)" : tool.rawValue
    }
    public static let unknown = Origin(tool: nil, sessionClosed: nil)
}

public enum SessionClassifier {
    static let terminals = ["/Terminal.app/", "/iTerm.app/", "/iTerm2.app/", "/Ghostty.app/", "/Warp.app/", "/WezTerm.app/",
                            "/kitty.app/", "/Alacritty.app/", "/Hyper.app/", "/Tabby.app/"]

    /// Command-line agents by the name of their program, or of the script an interpreter runs from a "bin" folder
    static let agents: [String: Tool] = ["claude": .claude, "grok": .grok, "codex": .codex, "gemini": .gemini, "copilot": .copilot,
                                         "opencode": .opencode, "aider": .aider]
    static let packages: [(String, Tool)] = [("/@openai/codex/", .codex), ("/@google/gemini-cli/", .gemini), ("/@github/copilot/", .copilot), ("/opencode-ai/", .opencode)]
    /// Only the app's own program counts: these apps also contain a Java runtime that may run the user's servers.
    static let jetbrains = ["/IntelliJ IDEA", "/WebStorm", "/PyCharm", "/PhpStorm", "/GoLand", "/RubyMine", "/Rider", "/CLion", "/RustRover"]

    /// Recognises the process of an agent, editor or terminal session itself.
    public static func tool(path: String, args: [String]) -> Tool? {
        let base = (path as NSString).lastPathComponent
        // For "node /path/cli.js" the script says more than the program.
        let script = args.dropFirst().first { !$0.hasPrefix("-") } ?? ""
        if base == "claude" || path.contains("/Claude.app/") || path.contains("/claude.app/")
            || path.contains("/claude/versions/") || script.contains("/@anthropic-ai/claude-code/") { return .claude }
        if base == "grok" || path.contains("/Grok.app/") || path.contains("/Grok Build.app/")
            || [path, script].contains(where: { $0.contains("/.grok/agent-host-daemon/") || $0.contains("/.grok/bin/") }) { return .grok }
        if path.contains("/Cursor.app/") || base == "cursor-agent"
            || [path, script].contains(where: { $0.contains("/cursor-agent/versions/") }) { return .cursor }
        if path.contains("/Visual Studio Code.app/") || path.contains("/Visual Studio Code - Insiders.app/") { return .vscode }
        if path.contains("/PortCaptain.app/Contents/MacOS/") { return .portcaptain }
        if let t = agents[base] { return t }
        if Classifier.isRuntime(path) {
            if let p = packages.first(where: { script.contains($0.0) }) { return p.1 }
            if script.hasSuffix("/bin/" + (script as NSString).lastPathComponent), let t = agents[(script as NSString).lastPathComponent] { return t }
        }
        if path.contains("/Windsurf.app/") { return .windsurf }
        if path.contains("/Zed.app/") || path.contains("/Zed Preview.app/") { return .zed }
        if path.contains(".app/Contents/MacOS/"), jetbrains.contains(where: path.contains) { return .jetbrains }
        if terminals.contains(where: path.contains) || base == "tmux" || base == "screen" { return .terminal }
        return nil
    }

    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "tcsh", "csh", "ksh", "login"]
    /// A shell waiting for the user to type, as opposed to one running a script or command.
    static func isInteractiveShell(_ p: ProcessSummary) -> Bool {
        shells.contains(p.name) && (p.name == "login" || p.args.dropFirst().allSatisfy { $0.hasPrefix("-") && $0 != "-c" })
    }
}

struct DetectedOrigin: Equatable {
    var tool: Tool
    var session: ProcessIdentity?
    /// Seen as a live parent, which is stronger than an inherited marker
    var fromParent: Bool
}

enum OriginDetector {
    /// Nearest recognised parent wins, so Claude running inside Cursor counts as Claude.
    /// Markers are used only if no parent is recognised. Without clear evidence the answer is nil.
    static func detect(ancestors: [ProcessSummary], markers: EnvMarkers, serverStart: ProcessIdentity,
                       lookup: (Int32) -> ProcessSummary?) -> DetectedOrigin? {
        for a in ancestors {
            if let t = SessionClassifier.tool(path: a.path, args: a.args) {
                // Servers started from this app are meant to outlive it, so there is no session to close.
                return DetectedOrigin(tool: t, session: t == .portcaptain ? nil : a.identity, fromParent: true)
            }
        }
        if markers.claudeCode {
            // Trust CLAUDE_PID only if it is a Claude process older than the server; otherwise the PID was reused.
            var session: ProcessIdentity?
            if let pid = markers.claudePID {
                if let s = lookup(pid), SessionClassifier.tool(path: s.path, args: s.args) == .claude,
                   s.identity.startDate <= serverStart.startDate {
                    session = s.identity
                } else {
                    session = ProcessIdentity(pid: pid, startSec: 0, startUsec: 0) // never matches a live process
                }
            }
            return DetectedOrigin(tool: .claude, session: session, fromParent: false)
        }
        switch markers.bundleID {
        case "com.microsoft.VSCode" where markers.termProgram == "vscode": return .init(tool: .vscode, session: nil, fromParent: false)
        // Cursor also sets TERM_PROGRAM=vscode, so only the bundle ID separates the two.
        case "com.todesktop.230313mzl4w4u92" where markers.termProgram == "vscode": return .init(tool: .cursor, session: nil, fromParent: false)
        case "com.apple.Terminal" where markers.termProgram == "Apple_Terminal",
             "com.googlecode.iterm2" where markers.termProgram == "iTerm.app": return .init(tool: .terminal, session: nil, fromParent: false)
        default: return nil
        }
    }
}

public struct OriginRecord: Codable, Equatable, Sendable {
    public var process: ProcessIdentity
    public var tool: Tool
    public var session: ProcessIdentity?
}

/// Remembers who started each server, keyed by PID and start time, in a small JSON file
/// shared by the app and the command-line tool.
public final class OriginStore {
    let file: URL
    public static var defaultFile: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/PortCaptain/origins.json")
    }
    public init(file: URL = OriginStore.defaultFile) { self.file = file }

    public func load() -> [ProcessIdentity: OriginRecord] {
        guard let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([OriginRecord].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.process, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Adds new records and drops those of processes that ended. Writes only if something changed.
    public func merge(_ new: [OriginRecord], isAlive: (ProcessIdentity) -> Bool = ProcessReader.isAlive) {
        let before = load()
        if new.allSatisfy({ before[$0.process] == $0 }), before.keys.allSatisfy(isAlive) { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }
        var all = load()
        for r in new { all[r.process] = r }
        let list = all.values.filter { isAlive($0.process) }.sorted { $0.process.pid < $1.process.pid }
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: file, options: .atomic) }
    }

    /// Live parent beats memory; memory beats inherited markers.
    static func resolve(detected: DetectedOrigin?, stored: OriginRecord?, process: ProcessIdentity,
                        isAlive: (ProcessIdentity) -> Bool) -> (origin: Origin, record: OriginRecord?) {
        var record: OriginRecord?
        if let d = detected, d.fromParent || stored == nil {
            record = OriginRecord(process: process, tool: d.tool, session: d.session)
        } else if let stored, stored.process == process {
            record = stored
        }
        guard let record else { return (.unknown, nil) }
        return (Origin(tool: record.tool, sessionClosed: record.session.map { !isAlive($0) }), record)
    }
}
