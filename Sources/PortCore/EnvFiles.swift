import Foundation

/// An env file of a project. Only its name and dates are looked at: nothing here ever opens or reads one.
public struct EnvFile: Hashable, Identifiable, Sendable {
    public let path: String
    public let modified: Date
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    /// A template for others, without real values
    public var isExample: Bool { ["example", "sample", "template", "dist"].contains { name.lowercased().split(separator: ".").contains(Substring($0)) } }

    /// Those a dev server reads, the most specific first
    static let used = [".env.development.local", ".env.local", ".env.development", ".env"]

    /// The env files of a project, and of the repository around it
    public static func list(_ folder: String, root: String? = nil) -> [EnvFile] {
        let fm = FileManager.default
        return ([folder] + (root.map { $0 == folder ? [] : [$0] } ?? [])).flatMap { dir -> [EnvFile] in
            let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 == ".env" || $0.hasPrefix(".env.") }
            func rank(_ n: String) -> Int { used.firstIndex(of: n) ?? used.count }
            return names.sorted { (rank($0), $0) < (rank($1), $1) }.compactMap { n in
                // Follows a link, since some projects share one file.
                let path = dir + "/" + n, real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                guard let a = try? fm.attributesOfItem(atPath: real), a[.type] as? FileAttributeType == .typeRegular, let d = a[.modificationDate] as? Date else { return nil }
                return EnvFile(path: path, modified: d)
            }
        }
    }

    /// Names of files changed after the server started, which it therefore hasn't read
    public static func changed(since l: Listener) -> [String] {
        guard l.kind == .dev, let folder = l.project?.folder ?? l.folder, !reloadsByItself(l) else { return [] }
        return list(folder, root: l.project?.root).filter { used.contains($0.name) && $0.modified > l.startDate }.map(\.name)
    }

    /// Next.js and Vite notice a changed env file themselves.
    static func reloadsByItself(_ l: Listener) -> Bool {
        l.process.args.contains { a in
            a.hasPrefix("next-server") || ["next", "vite", "vite.js", "nuxt", "nuxi", "astro"].contains((a.split(separator: " ").first.map(String.init) ?? a).split(separator: "/").last.map(String.init) ?? "")
        }
    }
}
