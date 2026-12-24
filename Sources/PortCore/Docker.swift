import Foundation

public enum Docker {
    static var cli: String? {
        Exec.firstExecutable(["/usr/local/bin/docker", "/opt/homebrew/bin/docker", NSHomeDirectory() + "/.docker/bin/docker",
                              NSHomeDirectory() + "/.orbstack/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"])
    }

    static func containersByPort() -> [Int: Container] {
        guard let cli, let r = try? Exec.run(cli, ["ps", "--no-trunc", "--format", "{{json .}}"], timeout: 3), r.status == 0 else { return [:] }
        return parse(r.out)
    }

    /// One JSON object per line, as printed by `docker ps --format '{{json .}}'`
    static func parse(_ text: String) -> [Int: Container] {
        var result: [Int: Container] = [:]
        for line in text.split(separator: "\n") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = o["ID"] as? String, let ports = o["Ports"] as? String else { continue }
            let c = Container(id: id, name: o["Names"] as? String ?? String(id.prefix(12)), image: o["Image"] as? String ?? "")
            for p in hostPorts(ports) { result[p] = c }
        }
        return result
    }

    /// "0.0.0.0:8080->80/tcp, [::]:3000-3001->3000-3001/tcp, 5432/tcp" gives 8080, 3000, 3001
    static func hostPorts(_ s: String) -> [Int] {
        s.split(separator: ",").flatMap { part -> [Int] in
            guard part.hasSuffix("/tcp"), let arrow = part.range(of: "->") else { return [] }
            let host = part[..<arrow.lowerBound]
            guard let colon = host.lastIndex(of: ":") else { return [] }
            let r = host[host.index(after: colon)...].split(separator: "-").compactMap { Int($0) }
            guard let a = r.first, let b = r.last, a <= b, a > 0, b <= 65535 else { return [] }
            return Array(a...b)
        }
    }

    static func stop(_ c: Container) throws -> Exec.Result {
        guard let cli else { throw StopError.failed("The docker command was not found.") }
        return try Exec.run(cli, ["stop", c.id], timeout: 30)
    }
}

public enum Brew {
    static var cli: String? { Exec.firstExecutable(["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]) }

    /// "/opt/homebrew/Cellar/redis/8.0/bin/redis-server" or ".../opt/redis/bin/..." gives "redis"
    static func formula(path: String) -> String? {
        for prefix in ["/opt/homebrew/opt/", "/opt/homebrew/Cellar/", "/usr/local/opt/", "/usr/local/Cellar/"] where path.hasPrefix(prefix) {
            return path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
        }
        return nil
    }

    /// Running as a Homebrew service: started by launchd and with Homebrew's launch agent in place.
    static func service(for p: ProcessSummary, home: String = NSHomeDirectory()) -> String? {
        guard p.ppid == 1, let f = [p.path, p.args.first ?? ""].lazy.compactMap(formula).first else { return nil }
        return FileManager.default.fileExists(atPath: "\(home)/Library/LaunchAgents/homebrew.mxcl.\(f).plist") ? f : nil
    }

    static func stopService(_ name: String) throws -> Exec.Result {
        guard let cli else { throw StopError.failed("The brew command was not found.") }
        var env = ProcessInfo.processInfo.environment
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return try Exec.run(cli, ["services", "stop", name], timeout: 60, environment: env)
    }
}
