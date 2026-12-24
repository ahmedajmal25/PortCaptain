import Darwin
import Foundation

public enum PortState: Equatable, Sendable {
    case free
    case inUse
    /// macOS did not let us test, for example ports that need admin rights
    case unknown(String)
}

public enum PortProbe {
    /// Briefly binds the port on every IPv4 and IPv6 address of this Mac. Never listens, so no connection can arrive.
    ///
    /// SO_REUSEADDR ignores leftovers of closed connections (TIME_WAIT). With it macOS allows a wildcard bind next to
    /// a listener on one address, which is why each address is tested and not only the wildcard.
    public static func test(_ port: Int) -> PortState {
        guard (1...65535).contains(port) else { return .unknown("not a valid port") }
        let p = in_port_t(port).bigEndian
        var denied = false, wildcardOK = false, lastError: Int32 = 0

        func attempt(_ family: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t, wildcard: Bool) -> Bool {
            let fd = socket(family, SOCK_STREAM, 0)
            guard fd >= 0 else { lastError = errno; return false }
            defer { close(fd) }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            if family == AF_INET6 { setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size)) }
            if bind(fd, addr, len) == 0 { if wildcard { wildcardOK = true }; return false }
            let e = errno
            if e == EADDRINUSE { return true }
            if e == EACCES || e == EPERM { denied = true }
            if wildcard { lastError = e }
            return false
        }

        var v4 = sockaddr_in()
        v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); v4.sin_family = sa_family_t(AF_INET); v4.sin_port = p
        var v6 = sockaddr_in6()
        v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); v6.sin6_family = sa_family_t(AF_INET6); v6.sin6_port = p
        func try4(_ a: sockaddr_in, _ w: Bool) -> Bool {
            var a = a
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                attempt(AF_INET, $0, socklen_t(MemoryLayout<sockaddr_in>.size), wildcard: w) } }
        }
        func try6(_ a: sockaddr_in6, _ w: Bool) -> Bool {
            var a = a
            return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                attempt(AF_INET6, $0, socklen_t(MemoryLayout<sockaddr_in6>.size), wildcard: w) } }
        }
        if try4(v4, true) || try6(v6, true) { return .inUse }

        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            defer { freeifaddrs(list) }
            var cur = list
            while let c = cur {
                defer { cur = c.pointee.ifa_next }
                guard let sa = c.pointee.ifa_addr else { continue }
                if sa.pointee.sa_family == sa_family_t(AF_INET) {
                    var a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    a.sin_port = p
                    if try4(a, false) { return .inUse }
                } else if sa.pointee.sa_family == sa_family_t(AF_INET6) {
                    var a = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    a.sin6_port = p
                    if try6(a, false) { return .inUse }
                }
            }
        }
        if denied { return .unknown("macOS only lets an administrator test this port") }
        return wildcardOK ? .free : .unknown(String(cString: strerror(lastError)))
    }

    /// First free port at or above `start` that nothing is known to listen on.
    public static func nextFree(from start: Int, occupied: Set<Int>) -> Int? {
        guard (1...65535).contains(start) else { return nil }
        return (start...65535).first { !occupied.contains($0) && test($0) == .free }
    }
}
