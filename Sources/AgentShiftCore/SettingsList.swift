import Foundation

/// Every setting, by a plain name, for agents and the command line.
public enum SettingsList {
    public enum Value: Equatable, Sendable {
        case on(Bool), number(Int)
        public var text: String { switch self { case .on(let b): b ? "on" : "off"; case .number(let n): "\(n)" } }
        var json: Any { switch self { case .on(let b): b; case .number(let n): n } }
    }
    enum Kind { case toggle(WritableKeyPath<Preferences, Bool>), number(WritableKeyPath<Preferences, Int>, ClosedRange<Int>), openAtLogin }

    public struct Item: @unchecked Sendable {
        public var name: String
        public var about: String
        var kind: Kind
    }

    static let openAtLogin = "open_at_login"
    public static let all: [Item] = [
        Item(name: "keep_awake", about: "Keep this Mac awake during a shift. On battery, only above \(PowerState.low)%.", kind: .toggle(\.keepAwake)),
        Item(name: "hide_crash_messages", about: "Hide \"quit unexpectedly\" windows during a shift. Applies from the next shift.", kind: .toggle(\.hideCrashDialogs)),
        Item(name: "pause_photo_analysis", about: "Pause macOS photo analysis during a shift when it gets busy.", kind: .toggle(\.pausePhotoAnalysis)),
        Item(name: "stop_leftovers", about: "During a shift, stop programs agents left running once they have gone unused.", kind: .toggle(\.stopLeftovers)),
        Item(name: "take_turns", about: "Let builds, typechecks and tests that agents start with agentshift run take turns, so all of them finish sooner. Works with or without a shift.", kind: .toggle(\.takeTurns)),
        Item(name: "clean_when_low", about: "During a shift, clean caches and old dependencies marked safe when space falls below low_space_gb.", kind: .toggle(\.cleanWhenLow)),
        Item(name: "stay_on_shift_after_restart", about: "Go back on shift after a restart, instead of giving the Mac back.", kind: .toggle(\.staysInAgentModeAfterRestart)),
        Item(name: "automatic_shifts", about: "Start a shift when nobody is at the Mac, an agent is working and the Mac is plugged in.", kind: .toggle(\.autoAgentMode)),
        Item(name: "automatic_after_minutes", about: "How long nobody has to be at the Mac before an automatic shift.", kind: .number(\.autoAgentModeMinutes, 1...720)),
        Item(name: "end_when_i_return", about: "End the shift when someone uses this Mac’s own keyboard or mouse.", kind: .toggle(\.autoReturn)),
        Item(name: "keep_t3_code_open", about: "Open T3 Code when AgentShift starts, and again if it quits.", kind: .toggle(\.keepT3CodeRunning)),
        Item(name: openAtLogin, about: "Open AgentShift when this Mac logs in.", kind: .openAtLogin),
        Item(name: "install_updates", about: "Install new versions of AgentShift by itself, when nobody is using the app. When off, it asks first.", kind: .toggle(\.installUpdates)),
        Item(name: "low_space_alert", about: "Show a notification on this Mac when space runs low.", kind: .toggle(\.lowDiskAlert)),
        Item(name: "low_space_gb", about: "Free space, in GB, that counts as low.", kind: .number(\.lowDiskWarningGB, 1...2000)),
        Item(name: "old_project_days", about: "Days without use before a project’s dependencies are safe to clean.", kind: .number(\.staleProjectDays, 1...3650)),
    ]

    public static func value(_ item: Item, _ p: Preferences, opensAtLogin: Bool) -> Value {
        switch item.kind {
        case .toggle(let path): .on(p[keyPath: path])
        case .number(let path, _): .number(p[keyPath: path])
        case .openAtLogin: .on(opensAtLogin)
        }
    }

    /// Checks a new value without storing it.
    static func parse(_ item: Item, _ raw: Any) throws -> Value {
        if case .number(_, let range) = item.kind {
            let number = (raw as? String).flatMap(Int.init) ?? (raw is String || isBool(raw) ? nil : (raw as? NSNumber)?.intValue)
            guard let number, range.contains(number) else { throw AgentShiftError("\(item.name) needs a number from \(range.lowerBound) to \(range.upperBound).") }
            return .number(number)
        }
        if isBool(raw), let b = raw as? Bool { return .on(b) }
        switch (raw as? String)?.lowercased() {
        case "on", "true", "yes": return .on(true)
        case "off", "false", "no": return .on(false)
        default: throw AgentShiftError("\(item.name) can be on or off.")
        }
    }

    private static func isBool(_ raw: Any) -> Bool { raw is Bool && CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() }

    static func apply(_ item: Item, _ value: Value, to p: inout Preferences) {
        switch (item.kind, value) {
        case (.toggle(let path), .on(let b)): p[keyPath: path] = b
        case (.number(let path, _), .number(let n)): p[keyPath: path] = n
        default: break
        }
    }

    static var schema: [String: Any] {
        Dictionary(uniqueKeysWithValues: all.map { item in
            var entry: [String: Any] = ["type": "boolean", "description": item.about]
            if case .number(_, let range) = item.kind { entry["type"] = "integer"; entry["minimum"] = range.lowerBound; entry["maximum"] = range.upperBound }
            return (item.name, entry)
        })
    }
}
