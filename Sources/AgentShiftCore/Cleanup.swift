import Foundation

public struct ProcRef: Codable, Sendable, Hashable {
    public var pid: Int32
    public var started: Date
}

public struct CleanupItem: Codable, Sendable, Identifiable, Hashable {
    public enum Category: String, Codable, Sendable, CaseIterable {
        case processes, simulators, projects, worktrees, caches
    }
    public enum Safety: String, Codable, Sendable {
        /// Comes back by itself: downloaded or rebuilt when next needed.
        case safe
        /// Worth a look first.
        case review
    }
    public enum Action: Codable, Sendable, Hashable {
        case stop(ProcRef)
        case shutDownSimulator(String)
        case deleteSimulator(String)
        case deleteRuntime(String)
        case deleteBuildFolders(project: String, folders: [String])
        case emptyCache(String)
        case prunePnpm
        case removeWorktree(repo: String, path: String)
    }
    public var id: String
    public var category: Category
    public var title: String
    public var detail: String
    public var bytes: Int64
    /// `bytes` is memory for running things and disk space for everything else.
    public var safety: Safety
    /// Why this can't be cleaned right now, usually because something is using it.
    public var blocked: String?
    public var action: Action
    /// For project folders. Missing in reports from older versions.
    public var rebuild: Rebuild?
    /// The size of each folder, in the order of the action.
    public var sizes: [Int64]?
    public var usesMemory: Bool { category == .processes || { if case .shutDownSimulator = action { true } else { false } }() }
}

/// Large folders AgentShift reports but never deletes.
public struct SpaceNote: Codable, Sendable, Identifiable, Hashable {
    public var title: String
    public var path: String
    public var why: String
    public var bytes: Int64
    public var id: String { path }
}

public struct CleanupReport: Codable, Sendable {
    public var scannedAt: Date
    public var items: [CleanupItem]
    public var notes: [SpaceNote]
    public var warning: String?

    public var safeItems: [CleanupItem] { items.filter { $0.safety == .safe && $0.blocked == nil } }
    public var safeDiskBytes: Int64 { safeItems.filter { !$0.usesMemory }.reduce(0) { $0 + $1.bytes } }
}

public struct CleanupResult: Sendable {
    public var cleaned: [CleanupItem] = []
    public var skipped: [(item: CleanupItem, reason: String)] = []
    public var diskFreed: Int64 = 0
}

/// Everything that decides whether something is in use. Taken once for a scan and
/// again just before each deletion.
public struct UsageContext: Sendable {
    public var t3: T3Snapshot
    public var table: ProcessTable
    public var jobPIDs: Set<Int32>
    public var activeFolders: [String]

    public init(t3: T3Snapshot, table: ProcessTable, jobPIDs: Set<Int32> = []) {
        self.t3 = t3; self.table = table; self.jobPIDs = jobPIDs
        activeFolders = Array(Set(t3.activeFolders.map(Files.real)))
    }

    public static func current(paths: Paths) -> UsageContext {
        UsageContext(t3: T3Code(paths: paths).snapshot(), table: .current(), jobPIDs: LaunchJobs.allPIDs())
    }

    static let unknown = "AgentShift can’t read what T3 Code is doing, so it’s leaving this alone"

    /// Why `folder` must be left alone, or nil if nothing is using it.
    public func use(of folder: String) -> String? {
        if case .unreadable = t3.state { return Self.unknown }
        let folder = Files.real(folder)
        if activeFolders.contains(where: { Files.overlaps($0, folder) }) { return "T3 Code has this folder open" }
        return program(using: folder)
    }

    /// `folder` as stored on disk.
    func program(using folder: String) -> String? {
        for p in table.all.values {
            if let cwd = p.cwd, cwd != "/", Files.contains(folder, cwd) { return "\(Self.shortName(p)) is running in it" }
            if p.arguments.contains(where: { $0.hasPrefix("/") && Files.contains(folder, $0) }) || Files.contains(folder, p.path) {
                return "\(Self.shortName(p)) is using it"
            }
        }
        return nil
    }

    public func running(anyOf tools: [String]) -> String? {
        for p in table.all.values {
            let words = [p.name] + p.arguments.prefix(3).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            if let tool = tools.first(where: words.contains) { return tool }
        }
        return nil
    }

    static func shortName(_ p: ProcInfo) -> String { p.name.isEmpty ? "A program" : p.name }
}

extension LaunchJobs {
    static func allPIDs() -> Set<Int32> {
        Set(Shell.run("/bin/launchctl", ["list"]).output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3, !parts[2].hasPrefix("application.") else { return nil }
            return Int32(parts[0])
        })
    }
}

// MARK: - Leftover processes

public enum Leftovers {
    public struct Found: Sendable { public var root: ProcInfo; public var kind: Kind; public var tree: [ProcInfo] }
    public enum Kind: String, Sendable {
        case agent = "Agent that lost its parent"
        case browser = "Automated browser"
        case mcp = "MCP server"
        case emulator = "Android emulator"
        case devServer = "Dev server"
        case buildHelper = "Build helper"
    }

    /// Finds developer programs whose parent has gone. Anything still attached to
    /// T3 Code, a terminal, an app or a launch agent has a living parent or a job, so it never appears here.
    public static func find(_ context: UsageContext, home: String, minimumAge: TimeInterval = 600, now: Date = Date()) -> [Found] {
        let t3Folder = home + "/.t3/"
        return context.table.all.values.compactMap { root -> Found? in
            guard root.parent == 1, !context.jobPIDs.contains(root.pid), now.timeIntervalSince(root.started) >= minimumAge else { return nil }
            // An app someone opened, such as Stream Deck, can have plugins that look just like an agent's helpers.
            // An app only counts when it is itself something agents start, such as a test browser.
            guard !root.path.contains(".app/") || Self.kind(root) != nil else { return nil }
            let tree = context.table.tree(root.pid)
            // T3 Code keeps its own helpers running on purpose.
            guard !tree.contains(where: { $0.path.hasPrefix(t3Folder) || $0.arguments.contains { $0.hasPrefix(t3Folder) } || $0.path.contains("/T3 Code") }) else { return nil }
            guard let kind = tree.lazy.compactMap(kind).first else { return nil }
            return Found(root: root, kind: kind, tree: tree)
        }.sorted { $0.root.started < $1.root.started }
    }

    static let runtimes: Set = ["node", "bun", "deno", "python", "python3", "Python", "ruby", "php", "npm", "pnpm", "yarn"]
    static let servers: Set = [
        "next", "vite", "astro", "nuxt", "expo", "metro", "webpack", "webpack-dev-server", "remix", "gatsby", "storybook", "start-storybook",
        "nodemon", "serve", "http-server", "wrangler", "docusaurus", "parcel", "rspack", "rsbuild", "http.server", "rails",
        "uvicorn", "gunicorn", "flask", "artisan", "react-native", "next-server", "strapi",
    ]

    /// `node server.js` rather than just `node`. Never the options, which can hold keys.
    static func program(_ p: ProcInfo) -> String {
        guard runtimes.contains(p.name), let script = p.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return UsageContext.shortName(p) }
        return "\(p.name) \((script as NSString).lastPathComponent)"
    }

    static func kind(_ p: ProcInfo) -> Kind? {
        let words = Set((p.arguments.prefix(6) + [p.path]).flatMap { arg -> [String] in
            let base = (arg as NSString).lastPathComponent
            return [base, (base as NSString).deletingPathExtension] + arg.split(separator: " ").prefix(3).map(String.init)
        })
        if p.name.hasPrefix("qemu-system") { return .emulator }
        if p.arguments.contains(where: { $0.hasPrefix("--headless") || $0 == "--enable-automation" }) || p.name.contains("headless") { return .browser }
        // Everything below is a command line program, never something inside an app.
        guard !p.path.contains(".app/") || runtimes.contains(p.name) else { return nil }
        if p.arguments.contains(where: { $0.contains("GradleDaemon") || $0.contains("KotlinCompileDaemon") }) { return .buildHelper }
        if !words.isDisjoint(with: ["tsserver", "esbuild", "turbo"]) { return .buildHelper }
        if p.name == "claude" || p.name == "codex" || words.contains("codex") && runtimes.contains(p.name) { return .agent }
        guard runtimes.contains(p.name) || p.name == "next-server" else { return nil }
        if p.arguments.dropFirst().prefix(3).contains(where: { $0.lowercased().contains("mcp") }) { return .mcp }
        return words.isDisjoint(with: servers) ? nil : .devServer
    }
}

// MARK: - Scanner

public struct CleanupScanner: Sendable {
    public static let reportFile = "cleanup.json"
    let paths: Paths
    let store: Store
    let staleDays: Int
    let extraFolders: [String]

    public init(paths: Paths, preferences: Preferences) {
        self.paths = paths; store = Store(paths: paths)
        staleDays = preferences.staleProjectDays; extraFolders = preferences.extraProjectFolders
    }

    public func lastReport() -> CleanupReport? {
        guard var report = (try? store.load(CleanupReport.self, from: Self.reportFile)) ?? nil else { return nil }
        for i in report.items.indices where report.items[i].rebuild == nil {
            if case .deleteBuildFolders(let project, let folders) = report.items[i].action { report.items[i].rebuild = Rebuild(project: project, folders: folders) }
        }
        return report
    }

    public func scan(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> CleanupReport {
        progress("Checking what’s running")
        let context = UsageContext.current(paths: paths)
        var items = processes(context)
        progress("Checking simulators")
        items += simulators(context)
        progress("Looking through your projects")
        items += projects(context) + worktrees(context)
        items += caches(context)
        progress("Measuring folders")
        items = await measure(items)
        let notes = await measureNotes()
        items.removeAll { !$0.usesMemory && $0.bytes < 20_000_000 && $0.action != .prunePnpm && $0.category != .worktrees }
        items.sort { ($0.blocked == nil ? 0 : 1, -$0.bytes) < ($1.blocked == nil ? 0 : 1, -$1.bytes) }
        var warning: String?
        if case .unreadable = context.t3.state { warning = "AgentShift couldn’t read what T3 Code is doing, so it won’t clean project folders or stop programs." }
        let report = CleanupReport(scannedAt: Date(), items: items, notes: notes, warning: warning)
        if !Task.isCancelled { try? store.save(report, to: Self.reportFile) }
        return report
    }

    func processes(_ context: UsageContext) -> [CleanupItem] {
        let found = Leftovers.find(context, home: paths.home.path)
        guard !found.isEmpty else { return [] }
        let ports = ProcessTable.listeningPorts()
        return found.map { f in
            let folder = f.root.cwd.flatMap { $0 == "/" ? nil : $0 }
            let listening = f.tree.flatMap { ports[$0.pid] ?? [] }
            let where_ = folder.map { "in \(paths.display($0))" }
            let port = listening.first.map { "on port \($0)" }
            // Names the program, so anyone can tell when it's one they want to keep.
            let age = "running for \(Format.duration(Date().timeIntervalSince(f.root.started))): \(Leftovers.program(f.root))"
            var blocked: String?
            if case .unreadable = context.t3.state { blocked = UsageContext.unknown }
            else if let folder, context.activeFolders.contains(where: { Files.overlaps($0, Files.real(folder)) }) { blocked = "T3 Code has this folder open" }
            return CleanupItem(
                id: "process:\(f.root.pid):\(Int(f.root.started.timeIntervalSince1970))", category: .processes,
                title: f.kind.rawValue, detail: [age, where_, port].compactMap { $0 }.joined(separator: ", "),
                bytes: f.tree.reduce(0) { $0 + $1.memory },
                safety: f.kind == .devServer || f.kind == .emulator ? .review : .safe, blocked: blocked,
                action: .stop(ProcRef(pid: f.root.pid, started: f.root.started)))
        }
    }

    // MARK: Simulators

    struct Device: Decodable { var udid: String; var name: String; var state: String; var isAvailable: Bool?; var dataPathSize: Int64? }
    struct DeviceList: Decodable { var devices: [String: [Device]] }
    struct Runtime: Decodable {
        var identifier: String; var version: String?; var sizeBytes: Int64?; var lastUsedAt: String?
        var runtimeIdentifier: String?; var deletable: Bool?; var platformIdentifier: String?
    }

    func simulators(_ context: UsageContext) -> [CleanupItem] {
        guard FileManager.default.fileExists(atPath: paths.home.path + "/Library/Developer/CoreSimulator/Devices"),
              Shell.run("/usr/bin/xcode-select", ["-p"]).output.contains("Xcode") else { return [] }
        let list = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"], timeout: 30)
        guard let devices = try? JSONDecoder().decode(DeviceList.self, from: Data(list.output.utf8)).devices else { return [] }
        var items: [CleanupItem] = []
        for (runtime, list) in devices {
            for d in list where d.state == "Booted" {
                let boot = context.table.all.values.first { $0.name == "launchd_sim" && $0.command.contains(d.udid) }
                items.append(CleanupItem(
                    id: "simulator-running:\(d.udid)", category: .simulators, title: "\(d.name) is running",
                    detail: context.t3.mayBeBusy ? "An agent may be using it" : "No agents are working",
                    bytes: boot.map { context.table.tree($0.pid).reduce(0) { $0 + $1.memory } } ?? 0,
                    safety: context.t3.mayBeBusy ? .review : .safe, blocked: nil, action: .shutDownSimulator(d.udid)))
            }
            for d in list where d.isAvailable == false {
                items.append(CleanupItem(
                    id: "simulator:\(d.udid)", category: .simulators, title: "\(d.name), \(Self.osName(runtime))",
                    detail: "Can’t start because \(Self.osName(runtime)) isn’t installed. Deleting it erases its apps and data",
                    bytes: d.dataPathSize ?? 0, safety: .review, blocked: nil, action: .deleteSimulator(d.udid)))
            }
        }
        let r = Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"], timeout: 30)
        let runtimes = (try? JSONDecoder().decode([String: Runtime].self, from: Data(r.output.utf8)))?.values.map { $0 } ?? []
        for old in runtimes where old.deletable == true {
            guard let version = old.version, let used = Dates.parse(old.lastUsedAt),
                  Date().timeIntervalSince(used) > 14 * 86400,
                  runtimes.contains(where: { $0.platformIdentifier == old.platformIdentifier && ($0.version ?? "").compare(version, options: .numeric) == .orderedDescending })
            else { continue }
            let id = old.runtimeIdentifier ?? "", count = devices[id]?.count ?? 0
            items.append(CleanupItem(
                id: "runtime:\(old.identifier)", category: .simulators, title: "\(Self.osName(id)) simulator system",
                detail: "Last used \(Format.duration(Date().timeIntervalSince(used))) ago. Its \(count) simulators stop working until you download it again",
                bytes: old.sizeBytes ?? 0, safety: .review, blocked: nil, action: .deleteRuntime(old.identifier)))
        }
        return items
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-1` → `iOS 27.1`
    static func osName(_ identifier: String) -> String {
        let parts = (identifier.split(separator: ".").last ?? "").split(separator: "-")
        return parts.isEmpty ? "Unknown" : "\(parts[0]) " + parts.dropFirst().joined(separator: ".")
    }

    // MARK: Projects

    static let buildFolders: Set = ["node_modules", ".next", ".nuxt", ".svelte-kit", ".turbo", "Pods", "target"]

    func projectFolders(_ context: UsageContext) -> [(root: String, title: String, last: Date?)] {
        var seen = Set<String>(), result: [(String, String, Date?)] = []
        for p in context.t3.projects {
            let root = Files.real(p.root)
            if Files.isRealFolder(root), seen.insert(root).inserted { result.append((root, p.title, p.lastActivity)) }
        }
        for parent in extraFolders {
            for folder in Files.subfolders(Files.real(parent)) where seen.insert(folder).inserted {
                result.append((folder, (folder as NSString).lastPathComponent, nil))
            }
        }
        return result
    }

    func projects(_ context: UsageContext) -> [CleanupItem] {
        projectFolders(context).compactMap { project in
            let folders = Self.findBuildFolders(in: project.root)
            guard !folders.isEmpty else { return nil }
            let last = [project.last, Files.modified(project.root + "/.git/logs/HEAD"), Files.modified(project.root + "/.git/index")]
                .compactMap { $0 }.max()
            let idle = last.map { Date().timeIntervalSince($0) } ?? 0
            let stale = last != nil && idle > Double(staleDays) * 86400, rebuild = Rebuild(project: project.root, folders: folders)
            return CleanupItem(
                id: "project:\(project.root)", category: .projects, title: project.title,
                detail: (last == nil ? "Last used unknown" : idle < 86400 ? "Used today" : "Last used \(Format.duration(idle)) ago"),
                bytes: 0, safety: stale && rebuild.isSure ? .safe : .review, blocked: context.use(of: project.root),
                action: .deleteBuildFolders(project: project.root, folders: folders), rebuild: rebuild)
        }
    }

    /// Folders a package manager or build can recreate: they need a matching manifest
    /// beside them, and nothing inside may be tracked by git.
    static func findBuildFolders(in root: String, depth: Int = 4) -> [String] {
        var result: [String] = []
        func visit(_ folder: String, _ left: Int) {
            for sub in Files.subfolders(folder) {
                let name = (sub as NSString).lastPathComponent
                if buildFolders.contains(name) { if canRebuild(name, in: folder), !isTracked(sub) { result.append(sub) } }
                else if left > 0, !name.hasPrefix(".") { visit(sub, left - 1) }
            }
        }
        visit(root, depth)
        return result
    }

    static func canRebuild(_ name: String, in folder: String) -> Bool {
        let has = { (file: String) in FileManager.default.fileExists(atPath: folder + "/" + file) }
        switch name {
        case "Pods": return has("Podfile")
        case "target": return has("Cargo.toml")
        default: return has("package.json")
        }
    }

    static func isTracked(_ path: String) -> Bool {
        let r = git(["ls-files", "--", path], in: (path as NSString).deletingLastPathComponent)
        // 128 means "not a git repository", so nothing is tracked. Any other failure counts as tracked.
        return r.status == 128 ? false : !r.ok || !r.output.isEmpty
    }

    static func git(_ arguments: [String], in folder: String) -> ShellResult {
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        return Shell.run("/usr/bin/git", ["-C", folder] + arguments, environment: env, timeout: 15)
    }

    // MARK: Worktrees

    func worktrees(_ context: UsageContext) -> [CleanupItem] {
        let t3Worktrees = Files.real(paths.t3Home.appending(path: "worktrees").path)
        return projectFolders(context).flatMap { project -> [CleanupItem] in
            guard FileManager.default.fileExists(atPath: project.root + "/.git") else { return [] }
            let trees = Self.git(["worktree", "list", "--porcelain"], in: project.root).output.components(separatedBy: "\n\n")
            return trees.dropFirst().compactMap { entry in
                let lines = entry.split(separator: "\n")
                guard let path = lines.first(where: { $0.hasPrefix("worktree ") }).map({ String($0.dropFirst(9)) }),
                      !lines.contains(where: { $0.hasPrefix("locked") }), Files.isRealFolder(path),
                      // T3 Code looks after its own worktrees.
                      !Files.contains(t3Worktrees, Files.real(path)), Self.worktreeProblem(path) == nil else { return nil }
                let branch = lines.first { $0.hasPrefix("branch ") }.map { $0.replacingOccurrences(of: "branch refs/heads/", with: "") }
                return CleanupItem(
                    id: "worktree:\(path)", category: .worktrees, title: "\(project.title): \(branch ?? "detached")",
                    detail: "Nothing uncommitted, and everything is pushed", bytes: 0, safety: .review,
                    blocked: context.use(of: path), action: .removeWorktree(repo: project.root, path: path))
            }
        }
    }

    /// Why a worktree still matters, or nil if everything in it is safely on a remote.
    static func worktreeProblem(_ path: String) -> String? {
        let status = git(["status", "--porcelain"], in: path)
        guard status.ok else { return "Git couldn’t check it" }
        guard status.output.isEmpty else { return "It has uncommitted changes" }
        // Removing a worktree also deletes ignored files, and some of those (.env.local) exist nowhere else.
        let ignored = git(["status", "--porcelain", "--ignored"], in: path)
        guard ignored.ok else { return "Git couldn’t check it" }
        if let keep = ignored.output.split(separator: "\n").map({ $0.dropFirst(3) }).first(where: { !isDisposable(String($0)) }) {
            return "It has a file git ignores: \(keep)"
        }
        let remote = git(["branch", "-r", "--contains", "HEAD"], in: path)
        return remote.ok && !remote.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "It has commits that aren’t pushed"
    }

    static func isDisposable(_ path: String) -> Bool {
        let name = (path.hasSuffix("/") ? String(path.dropLast()) : path).split(separator: "/").last.map(String.init) ?? path
        return buildFolders.contains(name) || ["dist", "build", "out", "coverage", ".cache", ".DS_Store", ".vercel", ".expo", ".docusaurus", "next-env.d.ts"].contains(name)
            || name.hasSuffix(".log") || name.hasSuffix(".tsbuildinfo")
    }

    // MARK: Caches

    struct Cache {
        var title: String, path: String, tools: [String]
        /// One line for the list. The rest shows when someone opens it.
        var answer: String, what: String, stays: String, back: String
        /// What goes, when it isn't everything in the folder.
        var goes: String?
        var note: String?
        var safety = CleanupItem.Safety.safe
        /// Only names that match this are deleted.
        var only: String?

        /// Copies of packages a tool downloaded once and can download again.
        static func packages(_ title: String, _ path: String, _ tools: [String], by tool: String, _ what: String = "packages") -> Cache {
            Cache(title: title, path: path, tools: tools, answer: "Spare copies of \(what). \(tool) gets them again by itself.",
                  what: "Copies of \(what) \(tool) downloaded before, kept so the next install is faster.", stays: "Your projects and the \(what) installed in them.",
                  back: "By itself. \(tool) downloads what it needs at the next install.")
        }

        func removable(in folder: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { name in only.map { name.range(of: $0, options: .regularExpression) != nil } ?? true }
        }
    }

    static let cacheList: [Cache] = [
        Cache(title: "Xcode builds", path: "Library/Developer/Xcode/DerivedData", tools: ["xcodebuild", "Xcode", "swift-build"],
              answer: "Old build files. Xcode makes them again at the next build.",
              what: "What Xcode built before, kept so the next build only does what changed.", stays: "Your projects, Xcode’s settings and apps you archived for the App Store.",
              back: "By itself. The next build of each project takes longer.", note: "Old build logs and test results go too."),
        Cache(title: "Device support files", path: "Library/Developer/Xcode/iOS DeviceSupport", tools: ["xcodebuild", "Xcode"],
              answer: "Xcode copies them again when you connect the iPhone or iPad.",
              what: "Files Xcode copied from an iPhone or iPad the first time it was connected, to find bugs on it. There’s a set for each iOS version.",
              stays: "Everything on your iPhone and iPad, and your projects.", back: "By itself, when you connect a device with that iOS version. It takes a few minutes.",
              note: "If you’ve updated the device since, the old set is probably no use any more.", safety: .review),
        .packages("npm downloads", ".npm/_cacache", ["npm", "npx", "npm-cli", "npx-cli"], by: "npm"),
        .packages("Yarn downloads", "Library/Caches/Yarn", ["yarn", "yarnpkg"], by: "Yarn"),
        Cache(title: "pnpm downloads", path: "Library/Caches/pnpm", tools: ["pnpm", "pnpx"], answer: "Lists and one-time tools. pnpm gets them again by itself.",
              what: "Lists of which package versions exist, and tools that ran once through pnpm dlx.", stays: "Your projects and the packages installed in them.",
              back: "By itself, the next time pnpm needs them."),
        .packages("Bun downloads", ".bun/install/cache", ["bun", "bunx"], by: "Bun"),
        .packages("CocoaPods downloads", "Library/Caches/CocoaPods", ["pod"], by: "CocoaPods", "libraries"),
        Cache(title: "Homebrew downloads", path: "Library/Caches/Homebrew", tools: ["brew"], answer: "Installers for tools you already have.",
              what: "Installers Homebrew already used, and its lists of what’s available.", stays: "Every tool and app Homebrew installed.",
              back: "By itself, when you install or update something."),
        Cache(title: "Gradle downloads and builds", path: ".gradle/caches", tools: ["java", "gradle"], answer: "Used for Android apps. The next Android build gets them again.",
              what: "Libraries for Android apps that Gradle downloaded, and parts it built before.", stays: "Your Android projects, the Android tools and your signing keys.",
              back: "By itself. The next Android build takes longer."),
        // The same folder can hold the profile of a browser agents use, with its logins. That stays.
        Cache(title: "Playwright browsers", path: "Library/Caches/ms-playwright", tools: ["playwright"], answer: "Browsers for testing websites. Agents download them again.",
              what: "Separate browsers that agents use to test websites.", stays: "Your own browsers, and any logins agents saved in theirs.",
              back: "The next time a test needs one, the agent runs npx playwright install. It doesn’t happen by itself.", goes: "The browsers",
              safety: .review, only: #"^[a-z_]+-\d+$"#),
        .packages("Python downloads (pip)", "Library/Caches/pip", ["pip", "pip3"], by: "pip"),
        .packages("Python downloads (uv)", ".cache/uv", ["uv", "uvx"], by: "uv"),
        Cache(title: "Go builds", path: "Library/Caches/go-build", tools: ["go"], answer: "Old build files. Go makes them again at the next build.",
              what: "What Go built before, kept so the next build only does what changed.", stays: "Your projects and the programs you built.", back: "By itself. The next build takes longer."),
        .packages("Rust downloads", ".cargo/registry/cache", ["cargo"], by: "Cargo"),
        Cache(title: "Chrome cache", path: "Library/Caches/Google/Chrome", tools: ["Google Chrome"], answer: "Copies of website files. Your logins, bookmarks and history stay.",
              what: "Pictures and other files from websites, kept so pages open faster.", stays: "Logins, passwords, bookmarks, history, extensions and open tabs. Chrome keeps those in another folder.",
              back: "By itself, as you browse. Pages open a little slower the first time."),
    ]

    func caches(_ context: UsageContext) -> [CleanupItem] {
        var items: [CleanupItem] = Self.cacheList.compactMap { cache in
            let path = paths.home.path + "/" + cache.path
            guard Files.isRealFolder(path) else { return nil }
            return CleanupItem(id: "cache:\(cache.path)", category: .caches, title: cache.title, detail: String(cache.answer.dropLast()), bytes: 0,
                               safety: cache.safety, blocked: Self.use(of: cache, path, context), action: .emptyCache(cache.path))
        }
        if Files.isRealFolder(paths.home.path + "/Library/pnpm/store"), Shell.find("pnpm", home: paths.home) != nil {
            items.append(CleanupItem(id: "pnpm-prune", category: .caches, title: "pnpm package store",
                                     detail: "The size isn’t known until it’s done", bytes: 0,
                                     safety: .safe, blocked: context.running(anyOf: ["pnpm", "pnpx"]).map { "\($0) is running" }, action: .prunePnpm))
        }
        return items
    }

    /// Tools can also run from their cache, such as a test browser or something started with uvx.
    static func use(of cache: Cache, _ folder: String, _ context: UsageContext) -> String? {
        context.running(anyOf: cache.tools).map { "\($0) is running" } ?? context.program(using: Files.real(folder))
    }

    // MARK: Sizes

    func measure(_ items: [CleanupItem]) async -> [CleanupItem] {
        let home = paths.home.path
        return await Self.limited(items, width: 4) { item in
            var item = item
            switch item.action {
            case .deleteBuildFolders(_, let folders):
                let sizes = folders.map(Files.size)
                item.sizes = sizes
                item.bytes = sizes.reduce(0, +)
            case .emptyCache(let path):
                let folder = home + "/" + path
                item.bytes = Self.cacheList.first { $0.path == path }.map { $0.removable(in: folder).reduce(0) { $0 + Files.size(folder + "/" + $1) } } ?? 0
            case .removeWorktree(_, let path): item.bytes = Files.size(path)
            default: break
            }
            return item
        }
    }

    func measureNotes() async -> [SpaceNote] {
        let list: [(String, String, String)] = [
            ("Claude Code conversations", ".claude/projects", "T3 Code needs these to continue your threads"),
            ("Codex conversations", ".codex/sessions", "T3 Code needs these to continue your threads"),
            ("T3 Code history", ".t3/userdata", "Your threads. T3 Code can trim old logs and browser files in its own settings"),
            ("Claude app virtual machine", "Library/Application Support/Claude/vm_bundles", "Used by the Claude app"),
            ("iOS simulator data", "Library/Developer/CoreSimulator/Devices", "Apps, logins and test data inside your simulators"),
            ("Android emulators", ".android/avd", "Apps, logins and test data inside your emulators"),
            ("Android tools", "Library/Android/sdk", "Needed to build Android apps"),
        ]
        let home = paths.home.path
        let notes = list.filter { Files.isRealFolder(home + "/" + $0.1) }.map { SpaceNote(title: $0.0, path: home + "/" + $0.1, why: $0.2, bytes: 0) }
        return await Self.limited(notes, width: 4) { note in
            var note = note
            note.bytes = Files.size(note.path)
            return note
        }.filter { $0.bytes > 500_000_000 }.sorted { $0.bytes > $1.bytes }
    }

    /// Runs `work` on a few items at a time, so measuring doesn't slow agents down.
    static func limited<T: Sendable>(_ items: [T], width: Int, _ work: @escaping @Sendable (T) -> T) async -> [T] {
        await withTaskGroup(of: (Int, T).self) { group in
            var result = items, next = 0
            func add() {
                guard next < items.count else { return }
                let i = next, item = items[i]
                next += 1
                group.addTask(priority: .utility) { (i, work(item)) }
            }
            for _ in 0..<width { add() }
            for await (i, item) in group { result[i] = item; add() }
            return result
        }
    }
}

// MARK: - Cleaner

public struct Cleaner: Sendable {
    let paths: Paths
    let context: @Sendable () -> UsageContext
    let log: ActivityLog

    public init(paths: Paths, context: (@Sendable () -> UsageContext)? = nil) {
        self.paths = paths
        self.context = context ?? { UsageContext.current(paths: paths) }
        log = ActivityLog(paths: paths)
    }

    public func clean(_ items: [CleanupItem], progress: @Sendable (String) -> Void = { _ in }) async throws -> CleanupResult {
        guard let lock = try Store(paths: paths).lock() else { throw AgentShiftError("AgentShift is already making changes. Try again in a moment.") }
        defer { lock.release() }
        var result = CleanupResult()
        for item in items {
            if Task.isCancelled { break }
            progress(item.title)
            let now = context()
            if let reason = blocker(item, now) ?? perform(item, now) { result.skipped.append((item, reason)); continue }
            result.cleaned.append(item)
            if !item.usesMemory { result.diskFreed += item.bytes }
        }
        if !result.cleaned.isEmpty || !result.skipped.isEmpty {
            let done = result.cleaned.map(\.title), left = result.skipped.map { "\($0.item.title) (\($0.reason))" }
            log.add(ActivityEntry(kind: result.cleaned.isEmpty ? .warning : .cleanup,
                                  title: result.diskFreed > 0 ? "Cleaned up to \(Format.bytes(result.diskFreed))" : "Cleanup finished",
                                  detail: ModeSwitcher.summary("Cleaned", done, "Left alone", left)))
        }
        return result
    }

    /// Checked again right before each item, because agents may have started since the scan.
    func blocker(_ item: CleanupItem, _ now: UsageContext) -> String? {
        switch item.action {
        case .stop(let ref):
            if case .unreadable = now.t3.state { return UsageContext.unknown }
            guard let found = Leftovers.find(now, home: paths.home.path, minimumAge: 0).first(where: { $0.root.pid == ref.pid }),
                  abs(found.root.started.timeIntervalSince(ref.started)) < 1.5 else { return "It already stopped" }
            if let cwd = found.root.cwd, cwd != "/", now.activeFolders.contains(where: { Files.overlaps($0, Files.real(cwd)) }) { return "T3 Code has this folder open" }
            return nil
        case .deleteBuildFolders(let project, _): return now.use(of: project)
        case .removeWorktree(_, let path): return now.use(of: path) ?? CleanupScanner.worktreeProblem(path)
        case .emptyCache(let path):
            guard let cache = CleanupScanner.cacheList.first(where: { $0.path == path }) else { return "AgentShift doesn’t know this folder" }
            return CleanupScanner.use(of: cache, paths.home.path + "/" + path, now)
        case .prunePnpm: return now.running(anyOf: ["pnpm", "pnpx"]).map { "\($0) is running" }
        case .shutDownSimulator, .deleteSimulator, .deleteRuntime: return nil
        }
    }

    /// Returns why it failed, or nil when it worked.
    func perform(_ item: CleanupItem, _ now: UsageContext) -> String? {
        switch item.action {
        case .stop(let ref): return stop(ref, now)
        case .shutDownSimulator(let id): return simctl(["shutdown", id])
        case .deleteSimulator(let id): return simctl(["delete", id])
        case .deleteRuntime(let id): return simctl(["runtime", "delete", id])
        case .deleteBuildFolders(let project, let folders):
            for folder in folders {
                let parent = (folder as NSString).deletingLastPathComponent, name = (folder as NSString).lastPathComponent
                guard Files.isRealFolder(folder) else { continue }
                guard CleanupScanner.buildFolders.contains(name), Files.contains(project, folder), Files.real(folder) == folder,
                      CleanupScanner.canRebuild(name, in: parent), !CleanupScanner.isTracked(folder) else { return "\(name) no longer looks safe to delete" }
                do { try FileManager.default.removeItem(atPath: folder) } catch { return error.localizedDescription }
            }
            return nil
        case .emptyCache(let relative):
            let folder = paths.home.path + "/" + relative
            guard Files.isRealFolder(folder), Files.real(folder) == Files.real(paths.home.path) + "/" + relative else { return "The folder has moved" }
            guard let cache = CleanupScanner.cacheList.first(where: { $0.path == relative }) else { return "AgentShift doesn’t know this folder" }
            var problem: String?
            for name in cache.removable(in: folder) {
                do { try FileManager.default.removeItem(atPath: folder + "/" + name) } catch { problem = error.localizedDescription }
            }
            return problem
        case .prunePnpm:
            guard let pnpm = Shell.find("pnpm", home: paths.home) else { return "pnpm wasn’t found" }
            var env = ProcessInfo.processInfo.environment
            let node = Shell.find("node", home: paths.home).map { ($0 as NSString).deletingLastPathComponent }
            env["PATH"] = [node, "/usr/bin", "/bin"].compactMap { $0 }.joined(separator: ":")
            let r = Shell.run(pnpm, ["store", "prune"], cwd: paths.home, environment: env, timeout: 600)
            return r.ok ? nil : "pnpm reported a problem"
        case .removeWorktree(let repo, let path):
            // No --force: git refuses if anything would be lost.
            let r = CleanupScanner.git(["worktree", "remove", path], in: repo)
            return r.ok ? nil : r.error.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func simctl(_ arguments: [String]) -> String? {
        let r = Shell.run("/usr/bin/xcrun", ["simctl"] + arguments, timeout: 120)
        return r.ok ? nil : r.error.split(separator: "\n").first.map(String.init) ?? "Xcode reported a problem"
    }

    private func stop(_ ref: ProcRef, _ now: UsageContext) -> String? {
        let tree = now.table.tree(ref.pid)
        for p in tree.reversed() where p.pid > 1 { kill(p.pid, SIGTERM) }
        for _ in 0..<20 {
            usleep(250_000)
            let after = ProcessTable.current(details: false)
            if !tree.contains(where: { after.all[$0.pid]?.started == $0.started }) { return nil }
        }
        return "It didn’t stop when asked"
    }
}
