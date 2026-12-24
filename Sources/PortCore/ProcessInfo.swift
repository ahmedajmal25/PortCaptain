import Darwin
import Foundation

/// macOS reuses PIDs, so a process is only ever identified by PID plus start time.
public struct ProcessIdentity: Hashable, Codable, Sendable {
    public let pid: Int32
    public let startSec: Int64
    public let startUsec: Int32
    public init(pid: Int32, startSec: Int64, startUsec: Int32) {
        self.pid = pid; self.startSec = startSec; self.startUsec = startUsec
    }
    public var startDate: Date { Date(timeIntervalSince1970: Double(startSec) + Double(startUsec) / 1_000_000) }
}

public struct ProcessSummary: Hashable, Sendable {
    public let identity: ProcessIdentity
    public let ppid: Int32
    public let uid: UInt32
    public let path: String
    public let args: [String]
    public init(identity: ProcessIdentity, ppid: Int32, uid: UInt32, path: String, args: [String]) {
        self.identity = identity; self.ppid = ppid; self.uid = uid; self.path = path; self.args = args
    }
    public var pid: Int32 { identity.pid }
    public var name: String { (path as NSString).lastPathComponent }
    public var command: String { args.isEmpty ? path : args.joined(separator: " ") }
}

/// The only environment values PortPilot keeps. Everything else is dropped while parsing,
/// because process environments contain tokens and passwords.
public struct EnvMarkers: Equatable, Sendable {
    public var claudeCode = false
    public var claudePID: Int32?
    public var termProgram: String?
    public var bundleID: String?
    public init(claudeCode: Bool = false, claudePID: Int32? = nil, termProgram: String? = nil, bundleID: String? = nil) {
        self.claudeCode = claudeCode; self.claudePID = claudePID; self.termProgram = termProgram; self.bundleID = bundleID
    }
}

public enum ProcessReader {
    /// Basic facts via sysctl. Works for other users' processes too. Zombies count as gone.
    static func basics(_ pid: Int32) -> (identity: ProcessIdentity, ppid: Int32, uid: UInt32, comm: String)? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        guard Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let comm = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (ProcessIdentity(pid: pid, startSec: Int64(start.tv_sec), startUsec: Int32(start.tv_usec)),
                info.kp_eproc.e_ppid, info.kp_eproc.e_ucred.cr_uid, comm)
    }

    public static func identity(_ pid: Int32) -> ProcessIdentity? { basics(pid)?.identity }
    public static func isAlive(_ id: ProcessIdentity) -> Bool { identity(id.pid) == id }

    public static func summary(_ pid: Int32) -> ProcessSummary? {
        guard let b = basics(pid) else { return nil }
        return ProcessSummary(identity: b.identity, ppid: b.ppid, uid: b.uid,
                              path: path(pid) ?? b.comm, args: argsAndMarkers(pid)?.args ?? [])
    }

    static func path(_ pid: Int32) -> String? {
        var buf = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix(Int(n)), as: UTF8.self) : nil
    }

    /// Parents, nearest first. Stops before launchd.
    public static func ancestors(of pid: Int32) -> [ProcessSummary] {
        var chain: [ProcessSummary] = []
        var seen: Set<Int32> = [pid]
        var next = basics(pid)?.ppid ?? 0
        while next > 1, seen.insert(next).inserted, chain.count < 64, let s = summary(next) {
            chain.append(s)
            next = s.ppid
        }
        return chain
    }

    /// Every living descendant of a process, for showing exactly what a stop will affect.
    public static func descendants(of pid: Int32) -> [ProcessSummary] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let n = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.stride)))
        var children: [Int32: [Int32]] = [:]
        for p in pids.prefix(max(0, n)) where p > 0 { if let b = basics(p) { children[b.ppid, default: []].append(p) } }
        var result: [ProcessSummary] = [], queue = children[pid] ?? [], seen: Set<Int32> = [pid]
        while !queue.isEmpty {
            let p = queue.removeFirst()
            guard seen.insert(p).inserted, let s = summary(p) else { continue }
            result.append(s)
            queue += children[p] ?? []
        }
        return result
    }

    static func argsAndMarkers(_ pid: Int32) -> (args: [String], markers: EnvMarkers)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        return parseProcArgs(Array(buf.prefix(size)))
    }

    /// Layout: argc (Int32), executable path, NUL padding, argv strings, environment strings.
    static func parseProcArgs(_ buf: [UInt8]) -> (args: [String], markers: EnvMarkers)? {
        guard buf.count > 4 else { return nil }
        let argc = Int(buf[0]) | Int(buf[1]) << 8 | Int(buf[2]) << 16 | Int(buf[3]) << 24
        guard argc >= 0, argc < 100_000 else { return nil }
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }
        while i < buf.count, buf[i] == 0 { i += 1 }
        func next() -> ArraySlice<UInt8>? {
            guard i < buf.count else { return nil }
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            defer { i += 1 }
            return buf[start..<i]
        }
        var args: [String] = []
        while args.count < argc, let s = next() { args.append(String(decoding: s, as: UTF8.self)) }
        while args.last == "" { args.removeLast() }   // left behind when a process renames itself

        var m = EnvMarkers()
        while let s = next() {
            guard let eq = s.firstIndex(of: UInt8(ascii: "=")) else { continue }
            func value() -> String { String(decoding: s[(eq + 1)...], as: UTF8.self) }
            switch String(decoding: s[..<eq], as: UTF8.self) {
            case "CLAUDECODE": m.claudeCode = value() == "1"
            case "CLAUDE_PID": m.claudePID = Int32(value())
            case "TERM_PROGRAM": m.termProgram = value()
            case "__CFBundleIdentifier": m.bundleID = value()
            default: break
            }
        }
        return (args, m)
    }

    /// Memory as Activity Monitor counts it, and CPU time used so far in seconds.
    static func usage(_ pid: Int32) -> (memory: UInt64, cpuSeconds: Double)? {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard rc == 0 else { return nil }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return (info.ri_phys_footprint, ticks * Double(tb.numer) / Double(tb.denom) / 1e9)
    }
}
