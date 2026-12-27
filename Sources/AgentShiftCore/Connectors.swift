import Foundation

/// Finds projects whose agents load claude.ai connectors (Linear, Gmail and so on) without ever using one,
/// by reading Claude Code's own history. Every agent reads the full list of connector tools before it starts,
/// which fills its memory sooner, so it stops more often to summarize.
public struct Connectors: Sendable {
    static let days = 30.0
    /// Fewer agents than this say too little about what a project needs.
    static let enough = 20
    static let cacheFile = "connector-use.json"
    static let key = "disableClaudeAiConnectors"

    public struct Unused: Sendable, Equatable {
        public var project: T3Project
        public var agents: Int
        public var tools: Int
        /// Such as Linear and Gmail, the one with the most tools first.
        public var names: [String] = []
    }
    struct Seen: Codable { var size: Int, modified: Date, used: Bool }

    let paths: Paths
    var claude: URL { paths.home.appending(path: ".claude") }

    public init(paths: Paths) { self.paths = paths }

    // MARK: Finding them

    /// Reads only what changed since last time. The first time can mean many gigabytes, which takes a few seconds.
    public func unused(in projects: [T3Project]) -> [Unused] {
        guard !Self.isOff(claude.appending(path: "settings.json")) else { return [] }
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: claude.appending(path: "projects").path)) ?? []
        guard !folders.isEmpty else { return [] }
        let store = Store(paths: paths)
        let old = ((try? store.load([String: Seen].self, from: Self.cacheFile)) ?? nil) ?? [:]
        var new: [String: Seen] = [:], found: [Unused] = []
        for project in projects where !isOff(in: project.root) {
            let own = Self.folderName(project.root)
            let copies = Self.worktrees(of: project.root).map(Self.folderName)
            // A longer name can be a subfolder or a neighbor ("app" and "app-web"). Either way, using a connector
            // there counts, because leaving one on costs less than turning a needed one off.
            let files = folders.filter { f in f.hasPrefix(own) || copies.contains { f.hasPrefix($0) } }
                .map { (mine: $0 == own || copies.contains($0), files: history($0)) }
            let mine = files.filter(\.mine).flatMap(\.files)
            guard mine.count >= Self.enough else { continue }
            let seen = Self.look(at: files.flatMap(\.files), known: old)
            new.merge(seen.files) { a, _ in a }
            guard !seen.used else { continue }
            let lists = mine.sorted { $0.modified > $1.modified }.prefix(8).map { Self.tools(URL(filePath: $0.path)) }
            guard let list = lists.max(by: { $0.count < $1.count }), !list.isEmpty else { continue }
            found.append(Unused(project: project, agents: mine.count, tools: list.count, names: Self.names(list)))
        }
        try? store.save(new, to: Self.cacheFile)
        return found.sorted { $0.agents > $1.agents }
    }

    /// Claude Code names a project's history folder after its path, with a dash for everything but letters and digits.
    static func folderName(_ path: String) -> String {
        String(path.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }

    static func worktrees(of root: String) -> [String] {
        let list = root + "/.git/worktrees"
        return ((try? FileManager.default.contentsOfDirectory(atPath: list)) ?? []).compactMap { name in
            guard let git = try? String(contentsOfFile: "\(list)/\(name)/gitdir", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                  git.hasSuffix("/.git") else { return nil }
            return String(git.dropLast(5))
        }
    }

    struct File { var path: String, size: Int, modified: Date }

    func history(_ folder: String) -> [File] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey], since = Date().addingTimeInterval(-Self.days * 86400)
        guard let all = FileManager.default.enumerator(at: claude.appending(path: "projects/\(folder)"), includingPropertiesForKeys: Array(keys)) else { return [] }
        return all.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "jsonl", let v = try? url.resourceValues(forKeys: keys),
                  let size = v.fileSize, let modified = v.contentModificationDate, modified > since else { return nil }
            return File(path: url.path, size: size, modified: modified)
        }
    }

    /// Newest first, a few at a time, and stops at the first use.
    static func look(at files: [File], known: [String: Seen]) -> (used: Bool, files: [String: Seen]) {
        nonisolated(unsafe) var result: [String: Seen] = [:], used = false
        let lock = NSLock(), queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        for f in files.sorted(by: { $0.modified > $1.modified }) {
            queue.addOperation {
                if lock.withLock({ used }) { return }
                var seen = Seen(size: f.size, modified: f.modified, used: false)
                if let k = known[f.path], k.used || (k.size == f.size && abs(k.modified.timeIntervalSince(f.modified)) < 1) { seen.used = k.used }
                else { seen.used = usesConnector(URL(filePath: f.path)) }
                lock.withLock { result[f.path] = seen; if seen.used { used = true } }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return (used, result)
    }

    /// Looks for a real call. The same names also show up in the tool lists agents are given.
    static func usesConnector(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return true }
        let call = Array(#"","name":"mcp__claude_ai_"#.utf8), id = Array(#""id":"toolu_"#.utf8)
        return data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return false }
            let end = start + bytes.count
            var from = start
            while let hit = memmem(from, end - from, call, call.count).map(UnsafeRawPointer.init) {
                let before = max(start, hit - 80)
                if memmem(before, hit - before, id, id.count) != nil { return true }
                from = hit + call.count
            }
            return false
        }
    }

    /// The connector tools an agent was told about when it started. They can come in more than one list.
    static func tools(_ file: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file), let head = try? handle.read(upToCount: 4_000_000) else { return [] }
        try? handle.close()
        var longest: [String] = []
        for line in head.split(separator: UInt8(ascii: "\n")).prefix(60) where line.range(of: Data(#""deferred_tools_delta""#.utf8)) != nil {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let list = entry["attachment"] as? [String: Any],
                  let names = list["addedNames"] as? [String] else { continue }
            let found = names.filter { $0.hasPrefix(prefix) }
            if found.count > longest.count { longest = found }
        }
        return longest
    }

    static let prefix = "mcp__claude_ai_"

    /// `mcp__claude_ai_Google_Drive__search_files` → `Google Drive`
    static func names(_ tools: [String]) -> [String] {
        var count: [String: Int] = [:]
        for tool in tools {
            let rest = tool.dropFirst(prefix.count)
            guard let end = rest.range(of: "__") else { continue }
            count[rest[..<end.lowerBound].replacingOccurrences(of: "_", with: " "), default: 0] += 1
        }
        return count.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    // MARK: Turning them off and on

    static func settingsFile(_ root: String) -> URL { URL(filePath: root).appending(path: ".claude/settings.local.json") }

    static func isOff(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return all[key] as? Bool == true
    }

    public func isOff(in root: String) -> Bool {
        Self.isOff(Self.settingsFile(root)) || Self.isOff(URL(filePath: root).appending(path: ".claude/settings.json"))
    }

    /// Adds one line to the project's own Claude Code settings on this Mac, and leaves the rest as it was.
    static func turnOff(in root: String) throws {
        let file = settingsFile(root), manager = FileManager.default
        guard manager.fileExists(atPath: root), !isOff(file) else { return }
        var text = "{\n  \"\(key)\": true\n}\n"
        if manager.fileExists(atPath: file.path) {
            guard let old = try? String(contentsOf: file, encoding: .utf8), let all = object(old), all[key] == nil, let open = old.firstIndex(of: "{") else {
                throw AgentShiftError("AgentShift couldn’t change \(file.path), so it left it alone.")
            }
            text = String(old[...open]) + "\n  \"\(key)\": true" + (all.isEmpty ? "" : ",") + String(old[old.index(after: open)...])
            guard object(text)?.count == all.count + 1 else { throw AgentShiftError("AgentShift couldn’t change \(file.path), so it left it alone.") }
        }
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        keepOutOfGit(root)
    }

    static func turnOn(in root: String) throws {
        let file = settingsFile(root), manager = FileManager.default
        guard isOff(file), let old = try? String(contentsOf: file, encoding: .utf8), let all = object(old) else { return }
        if all.count == 1 {
            try manager.removeItem(at: file)
            let folder = file.deletingLastPathComponent().path
            if (try? manager.contentsOfDirectory(atPath: folder))?.isEmpty == true { try? manager.removeItem(atPath: folder) }
            return
        }
        // With a comma after it, or before it when it's the last one.
        let line = #"\n?[ \t]*"\#(key)"\s*:\s*true"#
        for pattern in [line + #"\s*,"#, #",\s*"\#(key)"\s*:\s*true"#] {
            let text = old.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            if let now = object(text), now.count == all.count - 1, now[key] == nil { return try text.write(to: file, atomically: true, encoding: .utf8) }
        }
        throw AgentShiftError("AgentShift couldn’t change \(file.path). Remove \(key) from it yourself.")
    }

    static func object(_ text: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }

    /// These settings are for this Mac only, so they shouldn't show up as a change to commit.
    static func keepOutOfGit(_ root: String) {
        let git = "/usr/bin/git", name = ".claude/settings.local.json"
        guard FileManager.default.fileExists(atPath: root + "/.git"), !Shell.run(git, ["-C", root, "check-ignore", "-q", name]).ok else { return }
        let path = Shell.run(git, ["-C", root, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + (old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + name + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
