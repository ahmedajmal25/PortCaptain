import Foundation

/// Folders for PortCaptain's own files, closed to other accounts on this Mac.
enum PrivateFolder {
    static func make(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // One made by an earlier version may still be open to others.
        if (path as NSString).lastPathComponent == "PortCaptain" { chmod(path, 0o700) }
    }
}

/// Runs other programs. Arguments always go straight to the program; no shell is involved.
public enum Exec {
    public struct Result: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: Data
        public let timedOut: Bool
        public var out: String { String(decoding: stdout, as: UTF8.self) }
        public var err: String { String(decoding: stderr, as: UTF8.self) }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    public static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10,
                           environment: [String: String]? = nil) throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let environment { p.environment = environment }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()

        // Drain both pipes at once so a full pipe can never block the child.
        let o = Box(), e = Box()
        let readers = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        q.async(group: readers) { o.data = out.fileHandleForReading.readDataToEndOfFile() }
        q.async(group: readers) { e.data = err.fileHandleForReading.readDataToEndOfFile() }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL); exited.wait() }
        }
        if readers.wait(timeout: .now() + 2) == .timedOut {
            // A grandchild kept the pipe open. Do not touch the boxes, they may still be written to.
            return Result(status: p.terminationStatus, stdout: Data(), stderr: Data("output not closed".utf8), timedOut: true)
        }
        return Result(status: p.terminationStatus, stdout: o.data, stderr: e.data, timedOut: timedOut)
    }

    public static func firstExecutable(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
