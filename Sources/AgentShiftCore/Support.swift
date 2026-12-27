import Foundation

public enum AgentShift {
    public static let name = "AgentShift"
    public static let version = "1.0.0"
    public static let bundleID = "io.github.aldo555.agentshift"
}

/// Every location AgentShift reads or writes. Tests point `home` at a temporary folder.
public struct Paths: Sendable {
    public var home: URL
    public var support: URL
    public var t3Data: URL

    public init(home: URL, support: URL? = nil, t3Data: URL? = nil) {
        self.home = home
        self.support = support ?? home.appending(path: "Library/Application Support/AgentShift")
        self.t3Data = t3Data ?? home.appending(path: ".t3/userdata")
    }

    public static var standard: Paths {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = env["AGENTSHIFT_SUPPORT_DIR"].map { URL(filePath: $0) }
        let t3 = env["T3CODE_HOME"].map { URL(filePath: $0).appending(path: "userdata") }
        return Paths(home: home, support: support, t3Data: t3)
    }

    public var t3Home: URL { t3Data.deletingLastPathComponent() }

    public func ensureSupport() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    /// Shortens a path under the home folder to `~/…` for display.
    public func display(_ path: String) -> String {
        path == home.path || path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }
}

public struct ShellResult: Sendable {
    public var status: Int32
    public var output: String
    public var error: String
    public var timedOut: Bool
    public var ok: Bool { status == 0 && !timedOut }
}

/// For work that blocks for minutes, such as waiting for someone. On the shared threads, of which a small Mac has few,
/// it would hold up everything else.
public final class OwnThread: TaskExecutor {
    public init() {}
    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        Thread { job.runSynchronously(on: self.asUnownedTaskExecutor()) }.start()
    }
}

/// Goes through a list on a few threads of its own, and returns when all of it is done. An OperationQueue would borrow shared
/// threads, and on a Mac with three cores those can all be waiting for this very work, so nothing would ever move again.
enum Parallel {
    static func each<T>(_ items: [T], threads: Int = 4, quality: QualityOfService = .default, _ work: @escaping (T) -> Void) {
        nonisolated(unsafe) var next = 0
        let lock = NSLock(), done = DispatchGroup()
        for _ in 0..<min(threads, items.count) {
            done.enter()
            let thread = Thread {
                while let i = lock.withLock({ () -> Int? in defer { next += 1 }; return next < items.count ? next : nil }) {
                    autoreleasepool { work(items[i]) }
                }
                done.leave()
            }
            thread.qualityOfService = quality
            thread.start()
        }
        done.wait()
    }
}

public enum Shell {
    /// Runs a tool without a shell, so arguments are never re-interpreted.
    @discardableResult
    public static func run(
        _ tool: String, _ arguments: [String] = [], cwd: URL? = nil,
        environment: [String: String]? = nil, input: Data? = nil, timeout: TimeInterval = 20
    ) -> ShellResult {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        if let environment { process.environment = environment }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let typed = input.map { _ in Pipe() }
        process.standardInput = typed ?? FileHandle.nullDevice

        let outBox = DataBox(), errBox = DataBox()
        let readers = DispatchGroup()
        // Threads of their own. Shared ones can all be taken on a busy Mac, and then "no answer yet" would look like "no output".
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            readers.enter()
            let thread = Thread {
                while case let part = pipe.fileHandleForReading.availableData, !part.isEmpty { box.add(part) }
                readers.leave()
            }
            thread.stackSize = 256 * 1024
            thread.start()
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            return ShellResult(status: 127, output: "", error: error.localizedDescription, timedOut: false)
        }
        if let typed, let input {
            // The tool may exit without reading, which must not end AgentShift.
            _ = fcntl(typed.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? typed.fileHandleForWriting.write(contentsOf: input)
            try? typed.fileHandleForWriting.close()
        }
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        // A grandchild can hold the pipe open, so don't wait on it forever. What the tool said itself is in by then.
        _ = readers.wait(timeout: .now() + 2)
        return ShellResult(
            status: timedOut ? -1 : process.terminationStatus,
            output: String(decoding: outBox.data, as: UTF8.self),
            error: String(decoding: errBox.data, as: UTF8.self), timedOut: timedOut)
    }

    /// Finds a developer tool in the places they are normally installed. Apps opened
    /// from Finder don't inherit the shell's PATH.
    public static func find(_ name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        var folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        folders += [
            home.path + "/.local/bin", home.path + "/Library/pnpm", home.path + "/.bun/bin",
            home.path + "/.volta/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
        ]
        let nvm = home.path + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            folders += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        }
        return folders.lazy.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Data()
    var data: Data { lock.withLock { all } }
    func add(_ part: Data) { lock.withLock { all.append(part) } }
}

public enum Dates {
    public static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? style.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

public enum Format {
    /// Disk space, counted the way Finder does.
    public static func bytes(_ value: Int64) -> String { scaled(value, 1000) }
    /// Memory, counted the way Activity Monitor does, so a 36 GB Mac says 36 GB.
    public static func memory(_ value: Int64) -> String { scaled(value, 1024) }

    private static func scaled(_ value: Int64, _ base: Double) -> String {
        var amount = Double(max(0, value)), unit = 0
        let units = ["bytes", "KB", "MB", "GB", "TB"]
        while amount >= 999.5, unit < units.count - 1 { amount /= base; unit += 1 }
        let digits = unit >= 3 && amount < 100 ? 1 : 0
        return "\(amount.formatted(.number.precision(.fractionLength(0...digits)))) \(units[unit])"
    }
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return s % 3600 < 60 ? "\(s / 3600)h" : "\(s / 3600)h \(s % 3600 / 60)m" }
        return s / 86400 == 1 ? "1 day" : "\(s / 86400) days"
    }
}

/// JSON files plus one lock shared by the app and the command line tool.
public struct Store: Sendable {
    public let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func load<T: Decodable>(_ type: T.Type, from file: String) throws -> T? {
        let url = paths.support.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(T.self, from: Data(contentsOf: url))
    }

    public func save<T: Encodable>(_ value: T, to file: String) throws {
        try paths.ensureSupport()
        try Self.encoder.encode(value).write(to: paths.support.appending(path: file), options: .atomic)
    }

    public func remove(_ file: String) throws {
        let url = paths.support.appending(path: file)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Returns nil if the app or another command is already making changes.
    public func lock() throws -> StoreLock? {
        try paths.ensureSupport()
        let fd = open(paths.support.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentShiftError("AgentShift couldn’t open its lock file.") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        return StoreLock(fd: fd)
    }
}

public final class StoreLock: @unchecked Sendable {
    private var fd: Int32
    init(fd: Int32) { self.fd = fd }
    public func release() { if fd >= 0 { flock(fd, LOCK_UN); close(fd); fd = -1 } }
    deinit { release() }
}

public struct AgentShiftError: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct ActivityEntry: Codable, Identifiable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case agentMode, normalMode, cleanup, setup, warning }
    public var id = UUID()
    public var date = Date()
    public var kind: Kind
    public var title: String
    public var detail: String
    public init(kind: Kind, title: String, detail: String = "") {
        self.kind = kind; self.title = title; self.detail = detail
    }
}

public struct ActivityLog: Sendable {
    let paths: Paths
    public init(paths: Paths) { self.paths = paths }
    private var url: URL { paths.support.appending(path: "activity.jsonl") }

    public func add(_ entry: ActivityEntry) {
        do {
            try paths.ensureSupport()
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            var line = try e.encode(entry)
            line.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else { try line.write(to: url) }
        } catch { NSLog("AgentShift: couldn’t write activity: \(error)") }
    }

    public func recent(_ limit: Int = 200) -> [ActivityEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(limit).reversed().compactMap {
            try? Store.decoder.decode(ActivityEntry.self, from: Data($0.utf8))
        }
    }
}
