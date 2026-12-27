import Darwin
import Foundation

/// Compilers, typecheckers and test suites each want most of the processor and gigabytes of memory. A few at once finish
/// sooner than a dozen at once, so jobs started with `agentshift run` take turns.
public struct Turns: Sendable {
    public struct Job: Codable, Sendable, Equatable {
        public var command: String
        public var pid: Int32
        public var startedAt: Date
    }
    public struct Today: Codable, Sendable, Equatable {
        public var day = ""
        public var jobs = 0
        public var waited = 0
        /// Since AgentShift was installed, so a shift that runs past midnight can still be counted.
        public var allJobs = 0
        public var allWaited = 0
        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decode(String.self, forKey: .day)
            jobs = try c.decode(Int.self, forKey: .jobs)
            waited = try c.decode(Int.self, forKey: .waited)
            allJobs = try c.decodeIfPresent(Int.self, forKey: .allJobs) ?? jobs
            allWaited = try c.decodeIfPresent(Int.self, forKey: .allWaited) ?? waited
        }
    }

    /// Agents often stop a command after two minutes, so a job never waits longer than this.
    public static let longestWait: TimeInterval = 60
    /// Set for everything a job starts, so a script that uses `agentshift run` again doesn't wait for itself.
    static let marker = "AGENTSHIFT_TURN"
    public let limit: Int
    let folder: URL

    public init(paths: Paths, limit: Int? = nil) {
        folder = paths.support.appending(path: "turns")
        self.limit = limit ?? Self.limit(fastCores: Self.fastCores, memory: Int64(ProcessInfo.processInfo.physicalMemory))
    }

    /// Measured on a 10+4 core Mac with 36 GB, where 4 typechecks at once finished the most work and 12 took 5 times longer per job.
    /// Test suites that use every core gain as much: 12 at once took 34.6 seconds each, and 9.7 in turns.
    static func limit(fastCores: Int, memory: Int64) -> Int { max(1, min((fastCores * 2 + 4) / 5, Int(memory / 8_000_000_000))) }

    static var fastCores: Int {
        var count: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0 && count > 0 ? Int(count) : ProcessInfo.processInfo.activeProcessorCount
    }

    private func slot(_ i: Int) -> String { folder.appending(path: "slot-\(i)").path }

    /// Takes a free place and returns its open file. macOS frees the place when the file closes, even after a crash.
    func take(_ job: Job) -> Int32? {
        for i in 0..<limit {
            let fd = open(slot(i), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard fd >= 0 else { continue }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); continue }
            if let data = try? Store.encoder.encode(job) {
                ftruncate(fd, 0)
                _ = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
            }
            return fd
        }
        return nil
    }

    public func running() -> [Job] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("slot-") }.compactMap { name -> Job? in
            let path = folder.appending(path: name).path, fd = open(path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            if flock(fd, LOCK_SH | LOCK_NB) == 0 { return nil }
            return FileManager.default.contents(atPath: path).flatMap { try? Store.decoder.decode(Job.self, from: $0) }
        }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Waits for a place. Gives up after `longest`, and the job then runs anyway.
    func wait(_ job: Job, longest: TimeInterval = longestWait, memoryIsLow: () -> Bool = { Remote.memoryPressure != "normal" }, onWait: (Int) -> Void = { _ in }) -> (place: Int32?, seconds: TimeInterval) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date()
        var told = false
        while true {
            // With memory nearly full, one more job slows down all of them.
            let others = memoryIsLow() ? running().count : 0
            if others == 0, let place = take(job) { return (place, told ? Date().timeIntervalSince(start) : 0) }
            // The folder may not be writable, which must never stop the job.
            if others == 0, running().isEmpty { return (nil, 0) }
            if !told { told = true; onWait(running().count) }
            let waited = Date().timeIntervalSince(start)
            if waited >= longest { return (nil, waited) }
            usleep(200_000)
        }
    }

    // MARK: Counting

    static func day(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }

    public func today(_ now: Date = Date()) -> Today {
        let saved = FileManager.default.contents(atPath: folder.appending(path: "today.json").path).flatMap { try? Store.decoder.decode(Today.self, from: $0) }
        if let saved, saved.day == Self.day(now) { return saved }
        var fresh = Today()
        fresh.day = Self.day(now)
        fresh.allJobs = saved?.allJobs ?? 0
        fresh.allWaited = saved?.allWaited ?? 0
        return fresh
    }

    func count(waited: Bool, now: Date = Date()) {
        let lock = open(folder.appending(path: "today.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        flock(lock, LOCK_EX)
        var t = today(now)
        t.jobs += 1
        t.allJobs += 1
        if waited { t.waited += 1; t.allWaited += 1 }
        try? Store.encoder.encode(t).write(to: folder.appending(path: "today.json"), options: .atomic)
    }

    // MARK: Running

    /// Runs a command as if it had been typed directly: same folder, input, output and exit code.
    public func run(_ command: [String], enabled: Bool = true, note: @escaping (String) -> Void = { _ in }) -> Int32 {
        let nested = getenv(Self.marker) != nil
        var place: Int32?
        if enabled, !nested {
            let job = Job(command: command.joined(separator: " ").prefix(200).description, pid: getpid(), startedAt: Date())
            let turn = wait(job, onWait: { note("Waiting for \($0 == 1 ? "another heavy job" : "\($0) other heavy jobs") to finish first.") })
            place = turn.place
            if turn.seconds > 0 { note("Started after \(Int(turn.seconds.rounded(.up))) seconds.") }
            count(waited: turn.seconds > 0)
        }
        defer { if let place { close(place) } }
        setenv(Self.marker, "1", 1)
        return Self.spawn(command, note: note)
    }

    private static func spawn(_ command: [String], note: (String) -> Void) -> Int32 {
        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let failed = posix_spawnp(&pid, command[0], nil, nil, &argv, environ)
        guard failed == 0 else {
            note(failed == ENOENT ? "There’s no command called \(command[0])." : "\(command[0]) didn’t start: \(String(cString: strerror(failed))).")
            return failed == ENOENT ? 127 : 126
        }
        heavyJob = pid
        for s in [SIGTERM, SIGHUP] { signal(s, forward) }
        // In a terminal, Control-C already reaches the job.
        signal(SIGINT, isatty(STDIN_FILENO) == 1 ? SIG_IGN : forward)
        defer { heavyJob = 0; for s in [SIGTERM, SIGHUP, SIGINT] { signal(s, SIG_DFL) } }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 { if errno != EINTR { return 1 } }
        let ended = status & 0x7f
        return ended == 0 ? (status >> 8) & 0xff : 128 + ended
    }
}

private nonisolated(unsafe) var heavyJob: pid_t = 0
private let forward: @convention(c) (Int32) -> Void = { if heavyJob > 0 { kill(heavyJob, $0) } }
