import Foundation

/// What agents ran on this Mac, from the history Claude Code and Codex keep. Reads only, and nothing leaves this Mac.
struct History: Sendable {
    static let cacheFile = "agent-history.json"
    /// Goes up when the reading below changes, so files are read again.
    static let version = 1

    /// One thing an agent waited for. Saved as whole milliseconds, in a list, because a month can hold 100,000 of these.
    struct Call: Codable, Equatable {
        var start: Double, end: Double
        /// Leaves out time shared with another call of the same agent, so no second counts twice.
        var own = 0.0
        var sleep = 0.0, loopedSleep = 0.0
        /// Stopped at its time limit, so the work was lost.
        var stopped = false
        /// Places in the file's list of names.
        var steps: [Int] = []

        init(start: Double, end: Double) { self.start = start; self.end = end }
        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            func next() throws -> Double { Double(try list.decode(Int.self)) / 1000 }
            start = try next(); end = start + (try next()); own = try next(); sleep = try next(); loopedSleep = try next()
            stopped = try list.decode(Int.self) == 1
            while !list.isAtEnd { steps.append(try list.decode(Int.self)) }
        }
        func encode(to encoder: Encoder) throws {
            var list = encoder.unkeyedContainer()
            for n in [start, end - start, own, sleep, loopedSleep] { try list.encode(Int((n * 1000).rounded())) }
            try list.encode(stopped ? 1 : 0)
            for n in steps { try list.encode(n) }
        }
    }

    struct Digest: Codable, Equatable {
        var size = 0, modified = Date.distantPast
        var folder = ""
        var names: [String] = []
        /// File names of scripts that open a browser.
        var browserScripts: Set<String> = []
        var calls: [Call] = []
        /// Seconds of thinking and writing, by days since 1970.
        var thinking: [Int: Double] = [:]
        /// When, and how many seconds.
        var summaries: [[Double]] = []

        mutating func place(_ name: String) -> Int {
            if let i = names.firstIndex(of: name) { return i }
            names.append(name)
            return names.count - 1
        }
    }
    struct Cache: Codable { var version: Int, files: [String: Digest] }

    let paths: Paths
    static let web = "web", tools = "other tools"
    /// These wait for another agent or for the user, not for this Mac.
    static let notWaiting: Set<String> = ["Agent", "Task", "AskUserQuestion", "ExitPlanMode", "Workflow"]
    /// Longer than any normal limit. The Mac was asleep, or nobody was there to say yes.
    static let longest = 3600.0

    // MARK: Files

    /// Reads only what changed since last time. The first time can mean many gigabytes.
    func read(since: Date) -> [Digest] {
        let cache = paths.support.appending(path: Self.cacheFile)
        let old = (try? Data(contentsOf: cache)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }.flatMap { $0.version == Self.version ? $0.files : nil } ?? [:]
        let files = found(since: since)
        nonisolated(unsafe) var result: [String: Digest] = [:], changed = old.count != files.count
        let lock = NSLock(), queue = OperationQueue()
        // Four at a time leaves room for agents that are working.
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        // Big ones first, so the last one doesn't keep the others waiting.
        for f in files.sorted(by: { $0.size > $1.size }) {
            queue.addOperation {
                if let known = old[f.path], known.size == f.size, abs(known.modified.timeIntervalSince(f.modified)) < 1 { return lock.withLock { result[f.path] = known } }
                guard let data = try? Data(contentsOf: URL(filePath: f.path), options: .alwaysMapped) else { return }
                var digest = data.withUnsafeBytes { f.isCodex ? Self.codex($0) : Self.claude($0) }
                digest.size = f.size; digest.modified = f.modified
                lock.withLock { result[f.path] = digest; changed = true }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        if changed, (try? paths.ensureSupport()) != nil { try? JSONEncoder().encode(Cache(version: Self.version, files: result)).write(to: cache, options: .atomic) }
        return files.compactMap { result[$0.path] }
    }

    struct File { var path: String, size: Int, modified: Date, isCodex: Bool }

    func found(since: Date) -> [File] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        return [(".claude/projects", false), (".codex/sessions", true), (".codex/archived_sessions", true)].flatMap { folder, isCodex -> [File] in
            guard let all = FileManager.default.enumerator(at: paths.home.appending(path: folder), includingPropertiesForKeys: Array(keys)) else { return [] }
            return all.compactMap { item in
                guard let url = item as? URL, url.pathExtension == "jsonl", let v = try? url.resourceValues(forKeys: keys),
                      let size = v.fileSize, let modified = v.contentModificationDate, modified > since else { return nil }
                return File(path: url.path, size: size, modified: modified, isCodex: isCodex)
            }
        }
    }

    // MARK: Claude Code

    /// Most of a history file is what commands printed, so this looks for the few fields it needs and leaves the rest unread.
    static func claude(_ bytes: UnsafeRawBufferPointer) -> Digest {
        var d = Digest(), last: Double?, open: [String: Call] = [:], calls: [Call] = []
        for line in Lines(bytes) {
            // Newer versions keep other records in between, which start with their type.
            if line.starts(with: #"{"type":""#), !line.starts(with: #"{"type":"user""#), !line.starts(with: #"{"type":"assistant""#) { continue }
            if line.find(#""type":"progress""#, limit: 600) != nil { continue }
            if let role = line.find(#""role":""#, limit: 1200) {
                guard let t = line.time() else { continue }
                defer { last = t }
                if line.byte(role + 8) == UInt8(ascii: "u") {
                    if d.folder.isEmpty, let folder = line.text(after: #""cwd":""#) { d.folder = folder }
                    guard let id = line.text(after: #""tool_use_id":""#), var call = open.removeValue(forKey: id) else { continue }
                    call.end = t
                    call.stopped = line.find(#""timedOutAfterMs""#) != nil || line.find("Command timed out after", limit: 1200) != nil
                    // The answer came from a person, so this is their time and not the command's.
                    if let who = line.find(#""permissionDecision""#, last: 3000), line.find(#""source":"user_"#, from: who) != nil { call.start = t }
                    calls.append(call)
                } else {
                    // Longer gaps mean the Mac slept or the connection was gone.
                    if let last, t > last { d.thinking[Int(t / 86400), default: 0] += min(t - last, 900) }
                    guard line.find(#""type":"tool_use""#) != nil, let entry = line.json(), let message = entry["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] else { continue }
                    for block in content where block["type"] as? String == "tool_use" {
                        guard let id = block["id"] as? String, let name = block["name"] as? String, !notWaiting.contains(name) else { continue }
                        if name == "Write" || name == "Edit", let input = block["input"] as? [String: Any], let path = input["file_path"] as? String,
                           let text = (input["content"] ?? input["new_string"]) as? String, Steps.opensBrowser(text) { d.browserScripts.insert(Steps.fileName(path)) }
                        var call = Call(start: t, end: t)
                        if name == "Bash", let input = block["input"] as? [String: Any], let command = input["command"] as? String {
                            if input["run_in_background"] as? Bool == true { continue }
                            fill(&call, command, entry["cwd"] as? String ?? "", &d)
                        } else { call.steps = [d.place(["WebSearch", "WebFetch"].contains(name) ? web : tools)] }
                        open[id] = call
                    }
                }
            } else if line.find(#""compact_boundary""#, limit: 900) != nil, let entry = line.json(), let t = line.time() {
                last = t
                if let ms = (entry["compactMetadata"] as? [String: Any])?["durationMs"] as? Double { d.summaries.append([t, ms / 1000]) }
            }
        }
        d.calls = shared(calls)
        return d
    }

    private static func fill(_ call: inout Call, _ command: String, _ folder: String, _ d: inout Digest) {
        let steps = Steps(command, temporary: Steps.isTemporary(folder), known: d.browserScripts)
        call.steps = steps.names.map { d.place($0) }
        d.browserScripts.formUnion(steps.browserScripts)
        call.sleep = steps.sleep; call.loopedSleep = steps.loopedSleep
    }

    /// Agents can start several calls at once. Each second goes to the one that finished first after it.
    static func shared(_ calls: [Call]) -> [Call] {
        var last = 0.0
        return calls.sorted { $0.end < $1.end }.map { c in
            var c = c
            let own = max(0, c.end - max(c.start, last))
            c.own = own > longest ? 0 : own
            last = max(last, c.end)
            return c
        }
    }

    // MARK: Codex

    static func codex(_ bytes: UnsafeRawBufferPointer) -> Digest {
        var d = Digest(), calls: [Call] = [], started: Double?, turns: [(from: Double, to: Double)] = []
        for line in Lines(bytes) {
            if d.folder.isEmpty, line.find(#""session_meta""#, limit: 160) != nil, let folder = line.text(after: #""cwd":""#) { d.folder = folder; continue }
            if line.find(#""task_started""#, limit: 300) != nil { started = line.time(); continue }
            if line.find(#""task_complete""#, limit: 300) != nil || line.find(#""turn_aborted""#, limit: 300) != nil {
                if let from = started, let to = line.time() { turns.append((from, to)) }
                started = nil
                continue
            }
            guard line.find(#""CommandExecution""#, limit: 700) != nil || line.find(#""exec_command_end""#, limit: 300) != nil,
                  let t = line.time(), let payload = line.json()?["payload"] as? [String: Any] else { continue }
            let item = payload["item"] as? [String: Any] ?? payload
            guard ["item_completed", "exec_command_end"].contains(payload["type"] as? String ?? ""), let took = item["duration"] as? [String: Any] else { continue }
            let seconds = (took["secs"] as? Double ?? 0) + (took["nanos"] as? Double ?? 0) / 1e9
            var call = Call(start: t - seconds, end: t)
            let command = (item["command"] as? [String])?.last ?? item["command"] as? String ?? ""
            fill(&call, command, (item["cwd"] as? String ?? "").replacingOccurrences(of: "file://", with: ""), &d)
            calls.append(call)
        }
        d.calls = shared(calls)
        for turn in turns {
            let waited = d.calls.reduce(0) { $1.end > turn.from && $1.end <= turn.to ? $0 + $1.own : $0 }
            d.thinking[Int(turn.to / 86400), default: 0] += max(0, min(turn.to - turn.from, 6 * 3600) - waited)
        }
        return d
    }
}

/// Goes through a big file line by line without copying it.
struct Lines: Sequence, IteratorProtocol {
    private let bytes: UnsafeRawBufferPointer
    private var from = 0
    init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    mutating func next() -> Line? {
        while from < bytes.count, let base = bytes.baseAddress {
            let start = from
            let end = memchr(base + start, 10, bytes.count - start).map { UnsafeRawPointer($0) - base } ?? bytes.count
            from = end + 1
            if end - start > 40 { return Line(start: base + start, count: end - start) }
        }
        return nil
    }
}

struct Line {
    let start: UnsafeRawPointer, count: Int

    func byte(_ i: Int) -> UInt8 { i < count ? start.load(fromByteOffset: i, as: UInt8.self) : 0 }
    func starts(with text: StaticString) -> Bool { count >= text.utf8CodeUnitCount && memcmp(start, text.utf8Start, text.utf8CodeUnitCount) == 0 }

    /// Where the text is. Quotes inside a value are escaped, so a name in quotes is only found where it's a real field.
    func find(_ text: StaticString, from: Int = 0, limit: Int = .max, last: Int = .max) -> Int? {
        let a = Swift.max(from, last < count ? count - last : 0), b = Swift.min(count, limit)
        guard b > a else { return nil }
        return memmem(start + a, b - a, text.utf8Start, text.utf8CodeUnitCount).map { UnsafeRawPointer($0) - start }
    }

    /// A plain value. Paths and ids have nothing in them that needs unescaping.
    func text(after name: StaticString) -> String? {
        guard let i = find(name) else { return nil }
        let from = i + name.utf8CodeUnitCount
        guard let end = memchr(start + from, 34, count - from).map({ UnsafeRawPointer($0) - start }) else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: start + from, count: end - from), as: UTF8.self)
    }

    func json() -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: count, deallocator: .none))) as? [String: Any]
    }

    /// Always written as 2026-12-27T14:03:09.123Z. The system's date reader is far too slow for this many.
    func time() -> Double? {
        guard let i = find(#""timestamp":""#), i + 33 < count else { return nil }
        func number(_ from: Int, _ length: Int) -> Int? {
            var n = 0
            for k in 0..<length {
                let digit = Int(byte(i + 13 + from + k)) - 48
                guard (0...9).contains(digit) else { return nil }
                n = n * 10 + digit
            }
            return n
        }
        guard let y = number(0, 4), let m = number(5, 2), let day = number(8, 2), let h = number(11, 2), let min = number(14, 2), let s = number(17, 2) else { return nil }
        let ms = byte(i + 13 + 19) == UInt8(ascii: ".") ? number(20, 3) ?? 0 : 0
        // Days since 1970, counting years from March so that February comes last.
        let year = m <= 2 ? y - 1 : y, era = year / 400, inEra = year - era * 400, inYear = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + inEra * 365 + inEra / 4 - inEra / 100 + inYear - 719_468
        return Double(days * 86400 + h * 3600 + min * 60 + s) + Double(ms) / 1000
    }
}
