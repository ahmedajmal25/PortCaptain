import Foundation

public struct ProjectInfo: Hashable, Codable, Sendable {
    /// "web", or "shop / web" inside a monorepo
    public var name: String
    /// Name for the whole group of servers: the repo in a monorepo, otherwise same as `name`
    public var groupName: String
    /// Folder of the nearest package
    public var folder: String
    /// Repo root, or `folder` when there is none. Servers are grouped by this.
    public var root: String
    public var branch: String?
    /// False when no project file was found and the name is just the folder name
    public var hasMarker: Bool

    public var folderName: String { (folder as NSString).lastPathComponent }

    /// The folder name, if the package name has nothing in common with it. Typical for a project copied from a
    /// template whose package.json was never renamed: the name alone would point to the wrong project.
    public var differingFolderName: String? {
        func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let package = plain(name.components(separatedBy: CharacterSet(charactersIn: "/")).last ?? name), dir = plain(folderName)
        return package.isEmpty || dir.isEmpty || dir.contains(package) || package.contains(dir) ? nil : folderName
    }
}

/// What is checked out in a folder
public enum Checkout: Equatable, Sendable {
    case branch(String)
    /// Not in Git, or its branch can't be read
    case unknown
    case folderMissing
}

public struct ProjectDetector {
    static let markers = ["package.json", ".git", "pyproject.toml", "Cargo.toml", "go.mod", "Gemfile", "composer.json",
                          "requirements.txt", "manage.py", "pom.xml", "build.gradle", "build.gradle.kts", "deno.json",
                          "deno.jsonc", "mix.exs", "Package.swift", "pubspec.yaml"]
    let home: String
    /// Never treated as projects even though some contain .git (the home folder and Homebrew do on some Macs).
    let boundaries: Set<String>
    let fm = FileManager.default

    public init(home: String = NSHomeDirectory()) {
        self.home = Self.canonical(home)
        boundaries = [self.home, "/", "/Users", "/private", "/private/tmp", "/tmp", "/private/var", "/var", "/opt",
                      "/opt/homebrew", "/usr", "/usr/local", "/usr/local/Homebrew", "/Applications", "/Library", "/System", "/Volumes"]
    }

    static func canonical(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return (p as NSString).standardizingPath }
        defer { free(r) }
        return String(cString: r)
    }

    public func detect(folder rawFolder: String) -> ProjectInfo? {
        let cwd = Self.canonical(rawFolder)
        var chain: [String] = []
        var dir = cwd
        while !boundaries.contains(dir), dir != "/", !dir.isEmpty {
            chain.append(dir)
            dir = (dir as NSString).deletingLastPathComponent
        }
        // Files inside node_modules belong to the project above it.
        if let i = chain.lastIndex(where: { ($0 as NSString).lastPathComponent == "node_modules" }) {
            chain.removeFirst(i + 1)
        }
        guard let package = chain.first(where: { d in Self.markers.contains { exists(d, $0) } }) else {
            return plainFolder(cwd)
        }
        let above = chain[chain.firstIndex(of: package)!...]
        let root = above.first { exists($0, ".git") } ?? above.dropFirst().last(where: isWorkspaceRoot) ?? package
        let packageName = name(of: package)
        let branch = gitBranch(root: root)
        guard root != package else {
            return ProjectInfo(name: packageName, groupName: packageName, folder: package, root: root, branch: branch, hasMarker: true)
        }
        let repo = name(of: root)
        // "@shop/web" inside "shop" reads better as "shop / web"
        let short = packageName.hasPrefix("@") ? (packageName.split(separator: "/").last.map(String.init) ?? packageName) : packageName
        return ProjectInfo(name: "\(repo) / \(short)", groupName: repo, folder: package, root: root, branch: branch, hasMarker: true)
    }

    public func checkout(folder: String) -> Checkout {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { return .folderMissing }
        return detect(folder: folder)?.branch.map(Checkout.branch) ?? .unknown
    }

    private func plainFolder(_ cwd: String) -> ProjectInfo? {
        let temp = ["/private/tmp/", "/private/var/folders/"].contains { cwd.hasPrefix($0) }
        let inHome = cwd.hasPrefix(home + "/") && !cwd.hasPrefix(home + "/Library/")
            && !cwd.dropFirst(home.count + 1).hasPrefix(".")
        guard !boundaries.contains(cwd), temp || inHome else { return nil }
        let n = (cwd as NSString).lastPathComponent
        return ProjectInfo(name: n, groupName: n, folder: cwd, root: cwd, branch: nil, hasMarker: false)
    }

    private func exists(_ dir: String, _ file: String) -> Bool { fm.fileExists(atPath: dir + "/" + file) }

    private func packageJSON(_ dir: String) -> [String: Any]? {
        guard let d = fm.contents(atPath: dir + "/package.json") else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private func name(of dir: String) -> String {
        if let n = (packageJSON(dir)?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { return n }
        return (dir as NSString).lastPathComponent
    }

    private func isWorkspaceRoot(_ dir: String) -> Bool {
        exists(dir, "pnpm-workspace.yaml") || packageJSON(dir)?["workspaces"] != nil
    }

    /// Reads HEAD directly instead of starting git. Handles worktrees, where .git is a file.
    func gitBranch(root: String) -> String? {
        let dotGit = root + "/.git"
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dotGit, isDirectory: &isDir) else { return nil }
        var gitDir = dotGit
        if !isDir.boolValue {
            guard let line = text(dotGit), line.hasPrefix("gitdir:") else { return nil }
            let target = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
            gitDir = target.hasPrefix("/") ? target : root + "/" + target
        }
        guard let head = text(gitDir + "/HEAD") else { return nil }
        if head.hasPrefix("ref: refs/heads/") { return String(head.dropFirst(16)) }
        return head.count >= 7 ? "detached at " + head.prefix(7) : nil
    }

    private func text(_ path: String) -> String? {
        fm.contents(atPath: path).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
