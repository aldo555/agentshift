import AppKit
import Foundation

/// One installed app and all of its helpers, as a single thing you can close.
public struct RunningApp: Sendable, Identifiable, Hashable {
    public var path: String
    public var bundleID: String
    public var name: String
    public var pids: [Int32]
    public var hasWindows: Bool
    public var hidden: Bool
    public var memory: Int64
    public var job: LaunchJob?
    /// The app, its helpers and everything else that runs from inside it.
    public var processes: [Int32] = []
    public var id: String { bundleID }

    public init(path: String, bundleID: String, name: String, pids: [Int32], hasWindows: Bool = false,
                hidden: Bool = false, memory: Int64 = 0, job: LaunchJob? = nil) {
        self.path = path; self.bundleID = bundleID; self.name = name; self.pids = pids
        self.hasWindows = hasWindows; self.hidden = hidden; self.memory = memory; self.job = job
    }
}

/// A background job that starts an app and may restart it when it quits.
public struct LaunchJob: Codable, Sendable, Hashable {
    public var label: String
    public var plist: String
    public var restartsItself: Bool
    public init(label: String, plist: String, restartsItself: Bool) {
        self.label = label; self.plist = plist; self.restartsItself = restartsItself
    }
}

public enum AppChoice: String, Codable, Sendable { case close, keep }

public struct AppAdvice: Sendable, Hashable {
    public var choice: AppChoice
    public var reason: String
    /// Locked apps can't be closed at all.
    public var locked = false
}

public enum AppPolicy {
    static let locked: [String: String] = [
        "com.t3tools.t3code": "Runs your agents",
        AgentShift.bundleID: "This app",
        "com.apple.finder": "Part of macOS",
    ]

    static let keep: [(prefix: String, reason: String)] = [
        ("com.1password.", "May sign your commits and unlock keys"),
        ("com.agilebits.", "May sign your commits and unlock keys"),
        ("com.bitwarden.", "May unlock keys your agents need"),
        ("com.tinyapp.DBngin", "May be running a database"),
        ("com.postgresapp.", "May be running a database"),
        ("com.docker.", "May be running containers"),
        ("dev.kdrag0n.", "May be running containers"),
        ("dev.orbstack", "May be running containers"),
        ("io.podman", "May be running containers"),
        ("de.beyondco.herd", "May be running local sites"),
        ("com.electron.ollama", "May be running local models"),
        ("ai.ollama", "May be running local models"),
        ("ai.elementlabs.lmstudio", "May be running local models"),
        ("io.tailscale.", "Remote access"),
        ("com.tailscale.", "Remote access"),
        ("com.zerotier.", "Remote access"),
        ("com.cloudflare.", "Remote access"),
        ("net.mullvad.", "Network connection"),
        ("com.wireguard.", "Network connection"),
        ("com.teamviewer.", "Remote access"),
        ("com.philandro.anydesk", "Remote access"),
        ("com.edovia.", "Remote access"),
        ("com.p5sys.jump", "Remote access"),
        ("com.astropad.", "Remote access"),
        ("com.displaylink.", "Runs an external display"),
        ("com.apple.iphonesimulator", "Agents may be using it"),
        // Xcode, and Device Hub, which runs simulators since Xcode 27.
        ("com.apple.dt.", "Agents may be using it"),
        ("com.google.Chrome", "Agents may be using it"),
    ]

    static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.microsoft.VSCode", "com.todesktop.", "dev.zed.",
        "com.openai.", "com.anthropic.",
    ]

    public static func advice(for app: RunningApp, table: ProcessTable) -> AppAdvice {
        if let reason = locked[app.bundleID] { return AppAdvice(choice: .keep, reason: reason, locked: true) }
        if let match = keep.first(where: { app.bundleID.hasPrefix($0.prefix) }) {
            return AppAdvice(choice: .keep, reason: match.reason)
        }
        if terminals.contains(where: { app.bundleID.hasPrefix($0) }), hasWork(app, table) {
            return AppAdvice(choice: .keep, reason: "Something is running inside it")
        }
        return AppAdvice(choice: .close, reason: app.hasWindows ? "Not needed by agents" : "Background app")
    }

    /// True if the app has started a program that isn't part of the app itself or an idle shell.
    static func hasWork(_ app: RunningApp, _ table: ProcessTable) -> Bool {
        let shells: Set = ["zsh", "bash", "fish", "sh", "login", "-zsh", "nu"]
        return app.pids.flatMap(table.tree).contains { !Files.contains(app.path, $0.path) && !shells.contains($0.name) && !$0.path.isEmpty }
    }
}

public struct ClosedApp: Codable, Sendable, Hashable, Identifiable {
    public var bundleID: String
    public var name: String
    public var path: String
    public var hidden: Bool
    public var job: LaunchJob?
    /// The job was unloaded so it couldn't restart the app, and has to be loaded again.
    public var jobUnloaded = false
    /// What it used just before it quit. The processor part is a percentage of one core. Optional, because older sessions don't have them.
    public var memory: Int64?
    public var cpuPercent: Double?
    public var id: String { bundleID }
}

/// What mode switching needs from the system. Tests supply a fake.
public protocol AppControlling: Sendable {
    func runningApps(table: ProcessTable) async -> [RunningApp]
    func isRunning(_ app: ClosedApp) async -> Bool
    /// Asks the app to quit, as if you chose Quit. Never forces it.
    func quit(_ app: RunningApp) async -> Bool
    func unload(_ job: LaunchJob) async -> Bool
    func reopen(_ app: ClosedApp) async -> Bool
}

public struct SystemApps: AppControlling {
    let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    public func runningApps(table: ProcessTable) async -> [RunningApp] {
        let jobs = LaunchJobs.running(paths: paths)
        struct Item { var pid: Int32; var bundleID: String; var name: String; var path: String; var regular: Bool; var hidden: Bool }
        // Looked up one process at a time. NSWorkspace's own list only refreshes while the main
        // run loop turns, so it goes stale in the command line tool and the MCP server.
        let candidates = table.all.values.filter { $0.path.contains(".app/Contents/") }.map(\.pid)
        let items: [Item] = await MainActor.run {
            candidates.compactMap { pid in
                guard let app = NSRunningApplication(processIdentifier: pid), let path = app.bundleURL?.path, !app.isTerminated else { return nil }
                return Item(pid: pid, bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "",
                            path: Files.real(path), regular: app.activationPolicy == .regular, hidden: app.isHidden)
            }
        }
        let me = ProcessInfo.processInfo.processIdentifier
        var groups: [String: [Item]] = [:]
        for item in items {
            let outer = Self.outerApp(item.path)
            guard Self.isUserApp(outer, regular: item.regular), item.pid != me else { continue }
            groups[outer, default: []].append(item)
        }
        return groups.compactMap { path, items in
            guard let bundle = Bundle(path: path), let id = bundle.bundleIdentifier else { return nil }
            let main = items.first { $0.path == path }
            let pids = items.map(\.pid)
            let family = Set(pids.flatMap(table.tree).filter { Files.contains(path, $0.path) || $0.path.isEmpty }.map(\.pid)).union(pids)
            var app = RunningApp(
                path: path, bundleID: id, name: Self.displayName(path), pids: pids,
                hasWindows: items.contains(where: \.regular), hidden: main?.hidden ?? true,
                memory: family.reduce(0) { $0 + (table.all[$1]?.memory ?? 0) },
                job: pids.lazy.compactMap { jobs[$0] }.first)
            app.processes = family.sorted()
            return app
        }.sorted { $0.memory > $1.memory }
    }

    static func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// `/Applications/A.app/Contents/Helpers/B.app` belongs to `/Applications/A.app`.
    static func outerApp(_ path: String) -> String {
        guard let range = path.range(of: ".app/") else { return path }
        return String(path[..<range.lowerBound]) + ".app"
    }

    static func isUserApp(_ path: String, regular: Bool) -> Bool {
        guard path.hasSuffix(".app") else { return false }
        if path.hasPrefix("/System/Applications/") || path.contains("/Cryptexes/App/System/Applications/") { return regular }
        return !path.hasPrefix("/System/") && !path.hasPrefix("/usr/") && !path.hasPrefix("/Library/Apple/")
    }

    public func isRunning(_ app: ClosedApp) async -> Bool {
        ProcessTable.current(details: false).all.values.contains { Files.contains(app.path + "/Contents", $0.path) }
    }

    public func quit(_ app: RunningApp) async -> Bool {
        let started = ProcessTable.current(details: false)
        func stillRunning() -> [Int32] {
            let now = ProcessTable.current(details: false)
            // Compare start times so a recycled process number is never mistaken for the app.
            return app.pids.filter { pid in now.all[pid].map { $0.started == started.all[pid]?.started } ?? false }
        }
        // The app itself first: most helpers leave with it.
        let order = app.pids.sorted { a, _ in (started.all[a]?.path).map { Files.contains(app.path + "/Contents/MacOS", $0) } ?? false }
        for round in 0..<2 {
            let waiting = stillRunning()
            if waiting.isEmpty { return true }
            await MainActor.run {
                for pid in order where waiting.contains(pid) { _ = NSRunningApplication(processIdentifier: pid)?.terminate() }
            }
            for _ in 0..<(round == 0 ? 20 : 12) {
                try? await Task.sleep(for: .milliseconds(250))
                if stillRunning().isEmpty { return true }
            }
        }
        return stillRunning().isEmpty
    }

    public func unload(_ job: LaunchJob) async -> Bool {
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(job.label)"]).ok
    }

    /// Opens an app without bringing it to the front.
    static func open(_ path: String, arguments: [String]) async -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        config.arguments = arguments
        if let folder = ProcessInfo.processInfo.environment["AGENTSHIFT_SUPPORT_DIR"] { config.environment = ["AGENTSHIFT_SUPPORT_DIR": folder] }
        return (try? await NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: config)) != nil
    }

    /// Installed apps by name, for choosing one that isn't open.
    static func installed(home: URL) -> [(name: String, path: String)] {
        ["/Applications", "/Applications/Utilities", home.path + "/Applications", "/System/Applications"].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }
                .map { (displayName(folder + "/" + $0), folder + "/" + $0) }
        }
    }

    public func reopen(_ app: ClosedApp) async -> Bool {
        let domain = "gui/\(getuid())"
        if let job = app.job, FileManager.default.fileExists(atPath: job.plist) {
            if app.jobUnloaded { Shell.run("/bin/launchctl", ["bootstrap", domain, job.plist]) }
            Shell.run("/bin/launchctl", ["kickstart", "\(domain)/\(job.label)"])
            for _ in 0..<12 {
                if await isRunning(app) { return true }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard FileManager.default.fileExists(atPath: app.path) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = app.hidden
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: URL(filePath: app.path), configuration: config)
            return true
        } catch { return false }
    }
}

enum LaunchJobs {
    /// Launch agents that are running now, by process number.
    static func running(paths: Paths) -> [Int32: LaunchJob] {
        var labels: [String: Int32] = [:]
        for line in Shell.run("/bin/launchctl", ["list"]).output.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2)
            if parts.count == 3, let pid = Int32(parts[0]), !parts[2].hasPrefix("application.") { labels[String(parts[2])] = pid }
        }
        var result: [Int32: LaunchJob] = [:]
        for folder in [paths.home.path + "/Library/LaunchAgents", "/Library/LaunchAgents"] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".plist") {
                let plist = folder + "/" + file
                guard let data = FileManager.default.contents(atPath: plist),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = dict["Label"] as? String, let pid = labels[label] else { continue }
                let keepAlive = (dict["KeepAlive"] as? Bool) ?? (dict["KeepAlive"] is [String: Any])
                result[pid] = LaunchJob(label: label, plist: plist, restartsItself: keepAlive)
            }
        }
        return result
    }
}
