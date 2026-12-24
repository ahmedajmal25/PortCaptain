import Foundation

enum Classifier {
    static let databases: [String: String] = ["postgres": "PostgreSQL", "mysqld": "MySQL", "mariadbd": "MariaDB",
        "redis-server": "Redis", "redis-sentinel": "Redis Sentinel", "valkey-server": "Valkey", "mongod": "MongoDB", "mongos": "MongoDB"]
    static let runtimePrefixes = ["node", "bun", "deno", "python", "ruby", "php", "java", "go", "cargo", "dotnet", "beam.smp",
        "uvicorn", "gunicorn", "nginx", "caddy", "httpd", "hugo", "esbuild", "workerd", "air", "perl"]
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]

    static func isRuntime(_ path: String) -> Bool {
        let b = (path as NSString).lastPathComponent.lowercased()
        // "python3.12", "node22", "node"; but not "nodeinfo"
        return runtimePrefixes.contains { b == $0 || (b.hasPrefix($0) && b.dropFirst($0.count).allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }) }
    }

    static func classify(port: Int, process p: ProcessSummary, myUID: UInt32, hasProject: Bool) -> (Kind, String?) {
        let base = p.name
        if (port == 5000 || port == 7000), base == "ControlCenter" || base == "AirPlay Receiver" { return (.airplay, "AirPlay Receiver") }
        if let tool = SessionClassifier.tool(path: p.path, args: p.args) {
            return (.session, tool == .claude || tool == .grok ? "\(tool.rawValue) session" : "\(tool.rawValue) app")
        }
        if base.hasPrefix("com.docker.") || p.path.contains("/Docker.app/") || p.path.contains("/OrbStack.app/")
            || ["vpnkit", "limactl", "colima", "OrbStack Helper"].contains(base) { return (.docker, "Docker") }
        if p.uid != myUID { return (.system, nil) }
        if let db = databases[base] { return (.database, db) }
        let runtime = isRuntime(p.path)
        if systemPrefixes.contains(where: p.path.hasPrefix), !(runtime && p.path.contains(".framework/")) { return (.system, nil) }
        // Python from Homebrew or python.org runs inside a Python.app bundle, hence the runtime check first.
        if runtime { return (.dev, nil) }
        if p.path.contains(".app/Contents/") { return (.app, nil) }
        return hasProject ? (.dev, nil) : (.app, nil)
    }
}
