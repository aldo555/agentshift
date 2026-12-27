import Foundation

/// What a shift gave back: what closed apps used just before they quit, and photo analysis for as long as it's paused.
public struct Freed: Sendable, Equatable {
    public var memory: Int64 = 0
    /// Of one processor core.
    public var cpuPercent = 0.0

    public init(_ apps: [ClosedApp] = [], pausedPercent: Double = 0) {
        memory = apps.reduce(0) { $0 + ($1.memory ?? 0) }
        cpuPercent = apps.reduce(pausedPercent) { $0 + ($1.cpuPercent ?? 0) }
    }

    /// Of the whole processor. Nil when it's too little to mention.
    public var processor: Int? { processor(cores: ProcessInfo.processInfo.activeProcessorCount) }
    func processor(cores: Int) -> Int? {
        let share = Int((cpuPercent / Double(max(1, cores))).rounded())
        return share > 0 ? share : nil
    }

    public var text: String? {
        let parts = [memory > 0 ? "\(Format.memory(memory)) of memory" : nil, processor.map { "\($0)% of the processor" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }
    var sentence: String? { text.map { "Freed \($0)." } }
}

/// What came of the rest of a shift. Saved with it, so it survives a restart.
public struct ShiftTally: Codable, Sendable, Equatable {
    /// Programs agents left behind that were stopped.
    public var stopped = 0
    public var stoppedMemory: Int64 = 0
    public var diskCleaned: Int64 = 0
    /// What photo analysis used when it was paused, of one processor core.
    public var photoPercent = 0.0
    /// Heavy jobs counted before this shift.
    public var jobsBefore = 0
    public var waitedBefore = 0
}

/// One thing a shift does besides closing apps, and what came of it so far.
public struct ShiftEffect: Codable, Sendable, Equatable, Identifiable {
    public var what: String
    /// Nil outside a shift.
    public var result: String?
    public var id: String { what }

    /// Only what is turned on.
    public static func list(_ p: Preferences, session: AgentSession?, jobs: Turns.Today, power: PowerState, name: String) -> [ShiftEffect] {
        let tally = session?.tally ?? ShiftTally()
        func item(_ on: Bool, _ what: String, _ result: () -> String) -> ShiftEffect? {
            on ? ShiftEffect(what: what, result: session == nil ? nil : result()) : nil
        }
        return [
            item(p.keepAwake, "\(name) stays awake") { power.canStayAwake ? "On" : "Off, the battery is low" },
            item(p.takeTurns, "Agents’ builds, typechecks and tests take turns") {
                let count = max(0, jobs.allJobs - tally.jobsBefore), waited = max(0, jobs.allWaited - tally.waitedBefore)
                return count == 0 ? "None yet" : "\(count.formatted()) so far, \(waited.formatted()) waited"
            },
            item(p.stopLeftovers, "Programs agents leave behind get stopped") {
                tally.stopped == 0 ? "None yet" : "\(tally.stopped.formatted()) stopped, \(Format.memory(tally.stoppedMemory))"
            },
            item(p.pausePhotoAnalysis, "Photo analysis pauses when it gets busy") {
                guard session?.paused != nil else { return "Not busy" }
                let cores = (tally.photoPercent / 100).formatted(.number.precision(.fractionLength(0...1)))
                return tally.photoPercent < 5 ? "Paused" : "Paused, it used \(cores) \(cores == "1" ? "core" : "cores")"
            },
            item(p.cleanWhenLow, "Safe caches get cleaned below \(p.lowDiskWarningGB) GB") { tally.diskCleaned == 0 ? "Not needed yet" : "\(Format.bytes(tally.diskCleaned)) cleaned" },
            item(p.hideCrashDialogs, "Crash messages stay hidden") { "On" },
        ].compactMap { $0 }
    }
}
