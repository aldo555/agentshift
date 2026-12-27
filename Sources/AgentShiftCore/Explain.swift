import Foundation

/// One labeled line, such as "What stays: your code".
public struct Fact: Sendable, Hashable, Identifiable {
    public var label: String
    public var text: String
    public var id: String { label }
    init(_ label: String, _ text: String) { self.label = label; self.text = text }
}

/// How a project gets its folders back after a cleanup.
public struct Rebuild: Codable, Sendable, Hashable {
    public struct Step: Codable, Sendable, Hashable {
        public var command: String
        /// Relative to the project. Empty for the project itself.
        public var folder: String
        /// A lock file lists the exact versions, so the same ones come back.
        public var locked: Bool
    }
    public var steps: [Step] = []
    /// Somewhere other than the public package sites, which may need a sign-in that no longer works.
    public var privateSource: String?

    /// Whether everything comes back the way it was, without anyone having to think about it.
    public var isSure: Bool { steps.allSatisfy(\.locked) && privateSource == nil }

    static let locks = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun"), ("package-lock.json", "npm"), ("npm-shrinkwrap.json", "npm")]

    init(steps: [Step] = [], privateSource: String? = nil) { self.steps = steps; self.privateSource = privateSource }

    init(project: String, folders: [String]) {
        let has = { (file: String) in FileManager.default.fileExists(atPath: file) }
        let inside = { (folder: String) in folder == project ? "" : String(folder.dropFirst(project.count + 1)) }
        var installs: [Step] = [], pods: [Step] = []
        for folder in folders {
            let parent = (folder as NSString).deletingLastPathComponent
            switch (folder as NSString).lastPathComponent {
            case "Pods": pods.append(Step(command: "pod install", folder: inside(parent), locked: has(parent + "/Podfile.lock")))
            case "node_modules":
                // Packages in a workspace share the lock file of a folder above them.
                var at = parent, found: Step?
                while Files.contains(project, at) {
                    if let lock = Self.locks.first(where: { has(at + "/" + $0.0) }) { found = Step(command: "\(lock.1) install", folder: inside(at), locked: true); break }
                    at = (at as NSString).deletingLastPathComponent
                }
                installs.append(found ?? Step(command: "npm install", folder: inside(parent), locked: false))
            default: break
            }
        }
        var seen = Set<Step>()
        steps = (installs.sorted { $0.folder.count < $1.folder.count } + pods).filter { seen.insert($0).inserted }
        privateSource = Set([""] + steps.map(\.folder)).sorted().lazy.compactMap { Self.privateSource(in: $0.isEmpty ? project : project + "/" + $0) }.first
    }

    /// Reads only the address. These files can hold keys too.
    static func privateSource(in folder: String) -> String? {
        for file in [".npmrc", ".yarnrc", ".yarnrc.yml"] {
            guard let text = try? String(contentsOfFile: folder + "/" + file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where line.lowercased().contains("registry") && !line.hasPrefix("#") && !line.hasPrefix("//") {
                guard let at = line.range(of: #"https?://[^/\s"']+"#, options: .regularExpression), let host = URL(string: String(line[at]))?.host() else { continue }
                if !["registry.npmjs.org", "registry.yarnpkg.com", "npm.jsr.io"].contains(host) { return host }
            }
        }
        return nil
    }

    /// "Run pnpm install in the project and in mobile, then pod install in mobile/ios, or ask an agent to."
    var sentence: String? {
        guard !steps.isEmpty else { return nil }
        var order: [String] = []
        for step in steps where !order.contains(step.command) { order.append(step.command) }
        let parts = order.map { command -> String in
            let places = steps.filter { $0.command == command }.map { $0.folder.isEmpty ? "the project" : $0.folder }
            return "\(command) in " + (places.count > 3 ? "\(places.count) of its folders" : places.formatted(.list(type: .and)))
        }
        return "Run \(parts.joined(separator: ", then ")), or ask an agent to."
    }
}

// MARK: - Can I delete this?

public extension CleanupItem {
    /// The answer to "is it fine to clean this?", from no worry at all to think twice.
    enum Verdict: Int, Sendable, CaseIterable {
        case stops, safe, soon, gone, inUse
        public var title: String {
            switch self {
            case .stops: "Left running"
            case .safe: "Safe to delete"
            case .soon: "Also safe, but you may need these soon"
            case .gone: "Can’t be undone"
            case .inUse: "In use, so left alone"
            }
        }
        public var note: String? {
            switch self {
            case .stops: "This stops programs to free memory. Nothing is deleted."
            case .safe: "Each one comes back by itself when something needs it."
            case .soon: "None of this is your only copy of anything. You’d wait for it to download or build again."
            case .gone: "What’s inside these is gone for good. Delete them only if you don’t need it."
            case .inUse: nil
            }
        }
    }

    var verdict: Verdict {
        if blocked != nil { return .inUse }
        if usesMemory { return .stops }
        if case .deleteSimulator = action { return .gone }
        return safety == .safe ? .safe : .soon
    }

    /// One line that says whether it's fine to clean.
    var answer: String {
        if let blocked { return blocked + "." }
        switch action {
        case .emptyCache: return cache?.answer ?? detail + "."
        case .prunePnpm: return "Spare copies that make installs faster. Projects have their own."
        case .deleteBuildFolders: return detail + (safety == .safe ? ". Your code stays." : ". You’d need to install its packages again.")
        case .removeWorktree: return "Everything in it is on your Git server, and the branch stays."
        case .deleteSimulator: return "Can’t start any more. Its apps and data would be erased."
        case .deleteRuntime, .shutDownSimulator, .stop: return detail.prefix(1).uppercased() + detail.dropFirst() + "."
        }
    }

    private var cache: CleanupScanner.Cache? { if case .emptyCache(let path) = action { CleanupScanner.cacheList.first { $0.path == path } } else { nil } }

    /// Everything you'd want to know before cleaning it.
    var facts: [Fact] {
        let what = "What it is", goes = "What goes", stays = "What stays", back = "Getting it back", note = "Worth knowing"
        switch action {
        case .emptyCache(let path):
            guard let cache else { return [Fact(goes, "~/\(path)")] }
            return [Fact(what, cache.what), Fact(goes, (cache.goes.map { $0 + ", in " } ?? "Everything in ") + "~/\(path)"), Fact(stays, cache.stays), Fact(back, cache.back)]
                + (cache.note.map { [Fact(note, $0)] } ?? [])
        case .prunePnpm:
            return [Fact(what, "Copies of packages that pnpm keeps in one place, so projects can install them without downloading."),
                    Fact(goes, "The packages pnpm no longer counts as used. On a Mac that can be nearly all of them."),
                    Fact(stays, "Your projects and the packages installed in them. They keep working."),
                    Fact(back, "By itself. The next install in each project downloads its packages again.")]
        case .deleteBuildFolders:
            return projectFacts(what, goes, stays, back, note)
        case .removeWorktree(let repo, let path):
            return [Fact(what, "A second folder of \((repo as NSString).lastPathComponent), made to work on one branch."),
                    Fact(goes, "\(tilde(path)), with any packages and builds in it"),
                    Fact(stays, "The branch and all its commits, here and on your Git server. AgentShift checked that nothing in the folder is missing there."),
                    Fact(back, "Ask an agent to make a worktree for the branch again.")]
        case .deleteSimulator:
            return [Fact(what, "A pretend iPhone or iPad for testing apps. The iOS version it needs isn’t installed any more, so it can’t start."),
                    Fact(goes, "The simulator, with every app, login and test file in it. This can’t be undone."),
                    Fact(stays, "Your other simulators, your projects and your real devices."),
                    Fact("To keep it", "Install its iOS version again in Xcode’s settings, under Components. Then it starts with everything still in it.")]
        case .deleteRuntime:
            return [Fact(what, "An older system for simulators. You have a newer one installed."),
                    Fact(goes, "This one version. Simulators made for it can’t start without it."),
                    Fact(stays, "Those simulators, with the apps and data in them, and everything for newer versions."),
                    Fact(back, "Download it in Xcode’s settings, under Components, for as long as Apple offers it.")]
        case .shutDownSimulator:
            return [Fact(what, "A simulator that was started and left on."),
                    Fact("What stops", "The simulator and the app open in it."),
                    Fact(stays, "The apps, logins and files in it."),
                    Fact(back, "Open it again in the Simulator app, or let an agent do it.")]
        case .stop:
            return processFacts(what, "What stops", stays, back)
        }
    }

    private func projectFacts(_ what: String, _ goes: String, _ stays: String, _ back: String, _ note: String) -> [Fact] {
        guard case .deleteBuildFolders(let project, let folders) = action else { return [] }
        var names: [String] = [], count: [String: Int] = [:], size: [String: Int64] = [:]
        for (i, folder) in folders.enumerated() {
            let name = (folder as NSString).lastPathComponent
            if count[name] == nil { names.append(name) }
            count[name, default: 0] += 1
            if let sizes, i < sizes.count { size[name, default: 0] += sizes[i] }
        }
        names.sort { (size[$0] ?? 0) > (size[$1] ?? 0) }
        let list = names.map { name in
            (count[name]! > 1 ? "\(count[name]!) \(name) folders" : name) + (size[name].map { " (\(Format.bytes($0)))" } ?? "")
        }
        let packages = names.filter { ["node_modules", "Pods"].contains($0) }, builds = names.filter { !packages.contains($0) }
        var again = [rebuild?.sentence ?? (packages.isEmpty ? nil : "Install the project’s packages again, or ask an agent to.")].compactMap { $0 }
        if rebuild?.isSure == true, !packages.isEmpty { again.append("You get the same versions as now.") }
        if !builds.isEmpty { again.append("The next build makes \(builds.formatted(.list(type: .and))) again.") }
        var facts = [
            Fact(what, (packages.isEmpty ? "Files this project’s builds made." : builds.isEmpty ? "Packages this project downloaded." : "Packages this project downloaded, and files its builds made.") + " It isn’t code anyone wrote here."),
            Fact(goes, "\(list.formatted(.list(type: .and))), in \(tilde(project))"),
            Fact(stays, "Your code, changes you haven’t committed, .env files and everything else in the project."),
            Fact(back, again.joined(separator: " ")),
        ]
        if let source = rebuild?.privateSource {
            facts.append(Fact(note, "Some packages come from \(source). Make sure you can still sign in there, or they won’t come back."))
        } else if rebuild?.steps.contains(where: { !$0.locked }) == true {
            facts.append(Fact(note, "Nothing in the project lists the exact versions, so an install can bring newer ones than you have now."))
        }
        return facts
    }

    private func processFacts(_ what: String, _ stops: String, _ stays: String, _ back: String) -> [Fact] {
        let now = detail.isEmpty ? "" : " It’s been \(detail)."
        func facts(_ is_: String, _ stop: String, _ stay: String, _ again: String) -> [Fact] { [Fact(what, is_ + now), Fact(stops, stop), Fact(stays, stay), Fact(back, again)] }
        switch Leftovers.Kind(rawValue: title) {
        case .agent: return facts("An agent that kept going after the app that started it closed, so nobody can reply to it.", "Whatever it’s still doing.",
                                  "Its conversation and every file it changed.", "Continue the conversation in the app it came from.")
        case .browser: return facts("A browser an agent opened to test a website and never closed.", "That browser and its pages.",
                                    "Your own browser and its tabs.", "Agents open a new one when they need it.")
        case .mcp: return facts("A helper program for an agent that’s gone.", "The helper.",
                                "Agents that are working now. Each has its own helpers.", "New agents start their own.")
        case .emulator: return facts("An Android emulator that was left on.", "The emulator, and anything not saved in the app open in it.",
                                     "The apps, logins and files in it.", "Open it again in Android Studio, or let an agent do it.")
        case .devServer: return facts("A website or app that runs from its project folder while someone works on it.", "Its address on this Mac stops working, also on your phone.",
                                      "The project and all its files.", "Start it the way you did before, or ask an agent to.")
        case .buildHelper: return facts("A program that waits in memory to make the next build faster.", "The helper.",
                                        "Your projects and their builds.", "By itself, at the next build.")
        case nil: return facts("A program with nobody using it.", "The program.", "All files.", "Start it again.")
        }
    }

    private func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    /// Something to look at in Finder before deciding.
    func location(home: String) -> String? {
        switch action {
        case .deleteBuildFolders(let project, let folders):
            let biggest = zip(folders, sizes ?? []).max { $0.1 < $1.1 }?.0
            return biggest ?? folders.first ?? project
        case .emptyCache(let path): return home + "/" + path
        case .prunePnpm: return home + "/Library/pnpm/store"
        case .removeWorktree(_, let path): return path
        case .stop, .shutDownSimulator, .deleteSimulator, .deleteRuntime: return nil
        }
    }
}

public extension [CleanupItem] {
    /// What all of these have in common, in one line.
    var promise: String? {
        let kinds = Set(map(\.verdict)).subtracting([.inUse])
        if kinds.isEmpty { return nil }
        if kinds.contains(.gone) { return "Some of this can’t be undone." }
        return kinds == [.stops] ? "Stops programs. Nothing is deleted." : "Downloads and old builds. Your code, files and logins stay."
    }

    /// The last thing to read before cleaning: what stays, what you'd wait for, and what is gone for good.
    var confirmation: String {
        let names = { (verdict: CleanupItem.Verdict) in self.filter { $0.verdict == verdict }.map(\.title) }
        let list = { (names: [String]) in names.count > 4 ? "\(names.count) of these" : names.formatted(.list(type: .and)) }
        let gone = names(.gone), soon = names(.soon), stops = names(.stops), deletes = contains { !$0.usesMemory }
        var out: [String] = []
        if !gone.isEmpty { out.append("Gone for good: the apps and data in \(list(gone)).") }
        if deletes, count > gone.count + stops.count { out.append((gone.isEmpty ? "This" : "The rest") + " is downloads and old builds, and comes back when you need it. Your code, files and logins stay.") }
        if !soon.isEmpty { out.append("You’ll wait for a new install or download before you can use \(list(soon)) again.") }
        if !stops.isEmpty { out.append("\(stops.count == 1 ? "1 program stops" : "\(stops.count) programs stop").") }
        if deletes { out.append("It’s deleted right away, not moved to the Trash.") }
        out.append("Anything in use is skipped.")
        return out.joined(separator: "\n\n")
    }
}
