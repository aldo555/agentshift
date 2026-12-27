import Foundation

/// A macOS background job AgentShift paused, so it can be continued later.
public struct PausedJob: Codable, Sendable, Equatable {
    public var pid: Int32
    public var started: Date
    public var name: String
}

/// macOS saves work like photo analysis for when nobody is at the Mac, which is when agents work.
public enum BackgroundJobs {
    /// Only jobs that nothing else waits for, by exact path.
    static let known = [
        "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/mediaanalysisd": "Photo analysis",
        "/System/Library/PrivateFrameworks/PhotoAnalysis.framework/Versions/A/Support/photoanalysisd": "Photo analysis",
    ]
    /// Percent of one processor core. Below this, pausing gains nothing.
    static let busyPercent = 15.0

    static func busy(_ now: ProcessTable, before: ProcessTable) -> [(job: PausedJob, percent: Double)] {
        now.all.values.compactMap { p in
            guard let name = known[p.path], let percent = Busy.percent(p, now, before), percent >= busyPercent else { return nil }
            return (PausedJob(pid: p.pid, started: p.started, name: name), percent)
        }.sorted { $0.job.pid < $1.job.pid }
    }

    /// A process number can be reused, so the start time has to match too.
    static func isSame(_ job: PausedJob, _ table: ProcessTable) -> Bool {
        guard let p = table.all[job.pid] else { return false }
        return abs(p.started.timeIntervalSince(job.started)) < 1.5 && known[p.path] != nil
    }
}

/// What uses the processor right now, with an app and its helpers counted as one.
public struct Busy: Codable, Sendable, Equatable {
    public var name: String
    public var cpuPercent: Int
    public var memory: String

    static func percent(_ p: ProcInfo, _ now: ProcessTable, _ before: ProcessTable) -> Double? {
        let elapsed = now.takenAt.timeIntervalSince(before.takenAt)
        guard elapsed > 0.2, let old = before.all[p.pid], old.started == p.started else { return nil }
        return max(0, p.cpuSeconds - old.cpuSeconds) / elapsed * 100
    }

    /// An app and its helpers together, as a percentage of one core.
    static func percent(_ app: RunningApp, _ now: ProcessTable, _ before: ProcessTable) -> Double {
        app.processes.compactMap { now.all[$0] }.reduce(0) { $0 + (percent($1, now, before) ?? 0) }
    }

    static func top(_ now: ProcessTable, before: ProcessTable, limit: Int = 5) -> [Busy] {
        var cpu: [String: Double] = [:], memory: [String: Int64] = [:]
        for p in now.all.values where !p.path.isEmpty {
            let outer = SystemApps.outerApp(p.path)
            let name = BackgroundJobs.known[p.path] ?? (outer.hasSuffix(".app") ? String((outer as NSString).lastPathComponent.dropLast(4)) : p.name)
            cpu[name, default: 0] += percent(p, now, before) ?? 0
            memory[name, default: 0] += p.memory
        }
        return cpu.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.prefix(limit)
            .map { Busy(name: $0.key, cpuPercent: Int($0.value.rounded()), memory: Format.memory(memory[$0.key] ?? 0)) }
    }
}

/// Keeps long shifts tidy: stops programs agents left behind, once they have clearly gone unused.
public struct Tidier: Sendable {
    public static let interval: TimeInterval = 600
    static let minimumAge: TimeInterval = 3600
    static let idleSeconds = 2.0
    let paths: Paths
    /// Processor time each candidate had used at the last look.
    private var seen: [String: Double] = [:]
    private var lastLook: Date?
    private var lastDeepClean: Date?

    public init(paths: Paths) { self.paths = paths }

    public func isDue(_ now: Date = Date()) -> Bool { lastLook.map { now.timeIntervalSince($0) >= Self.interval } ?? true }

    /// Items that were here last time and have done nothing since. The first look only takes notes.
    public mutating func unused(_ items: [CleanupItem], _ context: UsageContext, now: Date = Date()) -> [CleanupItem] {
        let old = seen
        seen = [:]
        lastLook = now
        return items.filter { item in
            guard case .stop(let ref) = item.action, item.safety == .safe, item.blocked == nil, now.timeIntervalSince(ref.started) >= Self.minimumAge else { return false }
            let used = context.table.tree(ref.pid).reduce(0) { $0 + $1.cpuSeconds }
            seen[item.id] = used
            return old[item.id].map { used - $0 < Self.idleSeconds } ?? false
        }
    }

    public mutating func stopUnused(preferences: Preferences) async {
        let context = UsageContext.current(paths: paths)
        let items = unused(CleanupScanner(paths: paths, preferences: preferences).processes(context), context)
        await clean(items)
    }

    private func clean(_ items: [CleanupItem]) async {
        guard !items.isEmpty, let result = try? await Cleaner(paths: paths).clean(items) else { return }
        try? ModeSwitcher(paths: paths).note(result)
    }

    /// Cleans only what a scan marks safe, and at most every six hours, so it can't chase its own tail.
    public mutating func freeSpace(preferences: Preferences, now: Date = Date()) async {
        if let last = lastDeepClean, now.timeIntervalSince(last) < 6 * 3600 { return }
        lastDeepClean = now
        await clean(await CleanupScanner(paths: paths, preferences: preferences).scan().safeItems.filter { !$0.usesMemory })
    }
}

/// macOS checks every newly built program the first time it runs. Agents that compile code pay for that on each build,
/// unless the app they run in is allowed as a developer tool. The only way to know is to time it.
public struct FirstRun: Codable, Sendable {
    static let file = "first-run.json"
    static let slow = 0.08
    public var delay: Double
    public var measuredAt: Date

    /// Only means something for programs started by T3 Code, because macOS decides per app.
    static func measure(tool: String) -> Double? {
        guard (tool as NSString).lastPathComponent == "agentshift", FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "agentshift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var delays: [Double] = []
        for i in 0..<3 {
            let copy = folder.appending(path: "check\(i)")
            // A new signature makes it a program macOS hasn't seen before.
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                  (try? FileManager.default.copyItem(atPath: tool, toPath: copy.path)) != nil,
                  Shell.run("/usr/bin/codesign", ["--force", "-s", "-", "-i", UUID().uuidString, copy.path]).ok,
                  let first = time(copy.path), let second = time(copy.path) else { return nil }
            delays.append(max(0, first - second))
        }
        return delays.sorted()[1]
    }

    private static func time(_ tool: String) -> Double? {
        let start = Date()
        return Shell.run(tool, ["version"]).ok ? Date().timeIntervalSince(start) : nil
    }

    static var startedByT3Code: Bool {
        ProcessTable.current(details: false).ancestors(ProcessInfo.processInfo.processIdentifier).contains { $0.path.contains("/T3 Code") }
    }
}

/// Where the installed app is, seen from the command inside it.
public enum AppLocation {
    public static var tool: String { tool(for: Files.real(Bundle.main.executablePath ?? CommandLine.arguments[0])) }

    /// Inside the app this is the command next to it, never the app itself: running that would open a second AgentShift.
    static func tool(for program: String) -> String {
        let outer = SystemApps.outerApp(program)
        return program == main(outer) ? outer + "/Contents/Helpers/agentshift" : program
    }

    public static var app: String? {
        let outer = SystemApps.outerApp(tool)
        return outer.hasSuffix(".app") && FileManager.default.fileExists(atPath: main(outer)) ? outer : nil
    }

    /// The short name when Settings installed it, because every agent has to type it.
    static func command(home: URL) -> String {
        let link = home.appending(path: ".local/bin/agentshift").path
        return Files.real(link) == tool && Shell.find("agentshift", home: home) == link ? "agentshift" : tool
    }

    static func main(_ app: String) -> String { app + "/Contents/MacOS/AgentShift" }

    public static var isAppRunning: Bool {
        ProcessTable.current(details: false).all.values.contains { $0.path.hasSuffix("/AgentShift.app/Contents/MacOS/AgentShift") }
    }

    /// The app keeps the Mac awake and looks after a shift, so a shift started by an agent needs it open.
    public static func openInBackground() async -> Bool {
        if isAppRunning { return true }
        guard let app else { return false }
        return await SystemApps.open(app, arguments: ["--in-background"])
    }

    /// macOS only lets the app itself change this.
    public static func setOpensAtLogin(_ on: Bool) throws {
        guard let app else { throw AgentShiftError("Install AgentShift in Applications first.") }
        let r = Shell.run(main(app), ["--open-at-login", on ? "on" : "off"], timeout: 15)
        if !r.ok { throw AgentShiftError(r.error.isEmpty ? "macOS didn’t allow that." : r.error.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
