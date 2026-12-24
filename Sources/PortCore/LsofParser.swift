import Foundation

public struct RawSocket: Equatable, Sendable {
    public var pid: Int32
    public var uid: UInt32?
    public var command: String
    public var isIPv6: Bool
    /// Kernel address of the socket. Forked workers share it with their parent.
    public var device: String
    /// "*", "127.0.0.1", "::1"
    public var address: String
    public var port: Int
}

/// Parses `lsof -F` output: one field per line, the first character names the field.
public enum LsofParser {
    public static func parseListeners(_ text: String) -> [RawSocket] {
        var result: [RawSocket] = []
        var pid: Int32?
        var uid: UInt32?
        var command = "", type = "", device = "", name = ""

        func flush() {
            defer { type = ""; device = ""; name = "" }
            guard let pid, let (address, port) = splitName(name) else { return }
            result.append(RawSocket(pid: pid, uid: uid, command: command,
                                    isIPv6: type == "IPv6" || address.contains(":"),
                                    device: device, address: address, port: port))
        }
        for line in text.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "p": flush(); pid = Int32(value); uid = nil; command = ""
            case "f": flush()
            case "c": command = value
            case "u": uid = UInt32(value)
            case "t": type = value
            case "d": device = value
            case "n": name = value
            default: break
            }
        }
        flush()
        return result
    }

    /// "*:3000", "127.0.0.1:3000", "[::1]:3000", optionally followed by " (LISTEN)".
    static func splitName(_ raw: String) -> (String, Int)? {
        let name = raw.split(separator: " ").first.map(String.init) ?? raw
        guard !name.contains("->"), let colon = name.lastIndex(of: ":"),
              let port = Int(name[name.index(after: colon)...]), (1...65535).contains(port) else { return nil }
        var address = String(name[..<colon])
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        return address.isEmpty ? nil : (address, port)
    }

    /// Output of `lsof -a -p <pids> -d cwd -Fpn`
    public static func parseFolders(_ text: String) -> [Int32: String] {
        var result: [Int32: String] = [:]
        var pid: Int32?
        for line in text.split(separator: "\n") {
            if line.first == "p" { pid = Int32(line.dropFirst()) }
            if line.first == "n", let pid, line.dropFirst().first == "/" { result[pid] = String(line.dropFirst()) }
        }
        return result
    }

    /// True unless the address can only be reached from this Mac.
    public static func isNetworkReachable(_ address: String) -> Bool {
        let a = address.lowercased()
        if a == "*" || a == "0.0.0.0" || a == "::" { return true }
        if a == "localhost" || a == "::1" || a.hasPrefix("127.") || a.hasPrefix("::ffff:127.") { return false }
        if a.hasSuffix("%lo0") || a.hasPrefix("fe80:1::") { return false }
        return true
    }
}
