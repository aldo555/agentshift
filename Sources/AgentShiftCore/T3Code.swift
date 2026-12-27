import AppKit
import SQLite3

public struct T3Agent: Codable, Identifiable, Sendable, Hashable {
    public var id: String
    public var threadID: String
    public var title: String
    public var project: String?
    public var status: String
    public var model: String?
    public var provider: String?
    public var startedAt: Date?
    public var folder: String?
    public var needsYou: Bool
    public var subagents: Int
    public var memory: Int64 = 0
    public var cpuPercent: Double = 0

    public var statusText: String {
        if needsYou { return "Waiting for you" }
        switch status {
        case "queued": return "Queued"
        case "preparing", "starting": return "Starting"
        case "waiting": return "Waiting"
        default: return "Working"
        }
    }
}

public struct T3Project: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var root: String
    public var lastActivity: Date?
    public init(id: String, title: String, root: String, lastActivity: Date?) {
        self.id = id; self.title = title; self.root = root; self.lastActivity = lastActivity
    }
}

public struct T3Snapshot: Sendable {
    public enum State: Sendable, Equatable {
        case notInstalled
        case notRunning
        case running
        /// T3 Code is running but its data couldn't be read. AgentShift then assumes agents are busy.
        case unreadable(String)
    }
    public var state: State
    public var serverPID: Int32?
    public var version: String?
    public var tunnelConnected = false
    public var agents: [T3Agent] = []
    /// Folders with an agent running or a session still open.
    public var activeFolders: [String] = []
    public var projects: [T3Project] = []

    public init(state: State) { self.state = state }

    public var mayBeBusy: Bool {
        if case .unreadable = state { return true }
        return !agents.isEmpty
    }
}

/// Reads T3 Code's own state. Everything here is read-only.
public struct T3Code: Sendable {
    public static let bundleIDs = ["com.t3tools.t3code"]
    static let activeStatuses = "'queued','preparing','starting','running','waiting'"
    public let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    struct Runtime: Decodable {
        struct Tunnel: Decodable { var pid: Int32? }
        var pid: Int32
        var serverVersion: String?
        var connectTunnel: Tunnel?
    }

    public func snapshot() -> T3Snapshot {
        guard FileManager.default.fileExists(atPath: paths.t3Data.path) else { return T3Snapshot(state: .notInstalled) }
        let runtime = (try? Data(contentsOf: paths.t3Data.appending(path: "server-runtime.json")))
            .flatMap { try? JSONDecoder().decode(Runtime.self, from: $0) }
        let alive = runtime.map { ProcessTable.isAlive($0.pid) } ?? false

        var snap = T3Snapshot(state: alive ? .running : .notRunning)
        snap.version = runtime?.serverVersion
        snap.serverPID = alive ? runtime?.pid : nil
        snap.tunnelConnected = alive && (runtime?.connectTunnel?.pid.map(ProcessTable.isAlive) ?? false)
        do {
            let db = try Database(readOnly: paths.t3Data.appending(path: "statev2.sqlite"))
            snap.projects = try projects(db)
            // After a crash the last run can still say "running", so only trust it with a live server.
            if alive {
                snap.agents = try agents(db)
                snap.activeFolders = try openFolders(db) + snap.agents.compactMap(\.folder)
            }
        } catch {
            if alive { snap.state = .unreadable(error.localizedDescription) }
        }
        return snap
    }

    private func agents(_ db: Database) throws -> [T3Agent] {
        try db.query("""
            SELECT r.run_id, r.thread_id, r.status, coalesce(json_extract(r.payload_json,'$.startedAt'), r.requested_at),
              json_extract(r.payload_json,'$.modelSelection.model'), r.provider_instance_id, t.title,
              json_extract(t.payload_json,'$.worktreePath'), p.title, p.workspace_root,
              (SELECT count(*) FROM orchestration_v2_projection_runtime_requests q WHERE q.thread_id=r.thread_id AND q.status='pending'),
              (SELECT count(*) FROM orchestration_v2_projection_subagents s WHERE s.thread_id=r.thread_id AND s.status IN (\(Self.activeStatuses)))
            FROM orchestration_v2_projection_runs r
            JOIN orchestration_v2_projection_threads t ON t.thread_id=r.thread_id
            LEFT JOIN projection_projects p ON p.project_id=t.project_id
            WHERE r.status IN (\(Self.activeStatuses)) ORDER BY 4
            """) { row in
            T3Agent(
                id: row.text(0) ?? UUID().uuidString, threadID: row.text(1) ?? "", title: row.text(6) ?? "Untitled thread",
                project: row.text(8), status: row.text(2) ?? "running", model: row.text(4), provider: row.text(5),
                startedAt: Dates.parse(row.text(3)), folder: row.text(7) ?? row.text(9),
                needsYou: row.int(10) > 0, subagents: Int(row.int(11)))
        }
    }

    private func openFolders(_ db: Database) throws -> [String] {
        try db.query("""
            SELECT DISTINCT json_extract(payload_json,'$.cwd') FROM orchestration_v2_projection_provider_sessions
            WHERE status NOT IN ('stopped','failed','error')
            """) { $0.text(0) }.compactMap { $0 }
    }

    private func projects(_ db: Database) throws -> [T3Project] {
        let scratch = paths.t3Home.appending(path: "scratch").path
        return try db.query("""
            SELECT p.project_id, p.title, p.workspace_root,
              (SELECT max(t.updated_at) FROM orchestration_v2_projection_threads t WHERE t.project_id=p.project_id)
            FROM projection_projects p WHERE p.deleted_at IS NULL
            """) { T3Project(id: $0.text(0) ?? "", title: $0.text(1) ?? "", root: $0.text(2) ?? "", lastActivity: Dates.parse($0.text(3))) }
            .filter { !$0.root.isEmpty && $0.root != scratch }
    }

    /// The name to look for in Applications, which differs for nightly builds.
    static var appName: String {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first?.deletingPathExtension().lastPathComponent ?? "T3 Code"
    }

    /// The name you gave this Mac in T3 Code.
    public func macName() -> String {
        let name = (settings()?["environmentName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (1...20).contains(name.count) ? name : "This Mac"
    }

    /// T3 Code's settings, for the setup check. AgentShift never writes this file.
    public func settings() -> [String: Any]? {
        (try? Data(contentsOf: paths.t3Data.appending(path: "settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Adds memory and CPU for each agent, matching its folder to T3 Code's child processes.
    public static func addUsage(_ snap: inout T3Snapshot, table: ProcessTable, previous: ProcessTable?) {
        guard let server = snap.serverPID else { return }
        let roots = table.all.values.filter { $0.parent == server }
        for i in snap.agents.indices {
            guard let folder = snap.agents[i].folder.map(Files.real) else { continue }
            let tree = roots.filter { $0.cwd.map(Files.real) == folder }.flatMap { table.tree($0.pid) }
            snap.agents[i].memory = tree.reduce(0) { $0 + $1.memory }
            guard let previous else { continue }
            let elapsed = table.takenAt.timeIntervalSince(previous.takenAt)
            guard elapsed > 0.2 else { continue }
            snap.agents[i].cpuPercent = tree.reduce(0) { sum, p in
                guard let before = previous.all[p.pid], before.started == p.started else { return sum }
                return sum + max(0, p.cpuSeconds - before.cpuSeconds) / elapsed * 100
            }
        }
    }
}

final class Database {
    private var handle: OpaquePointer?

    init(readOnly url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw AgentShiftError("T3 Code’s database wasn’t found.") }
        let uri = "file:" + (url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path) + "?mode=ro"
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle); handle = nil
            throw AgentShiftError("T3 Code’s database couldn’t be opened: \(message)")
        }
        sqlite3_busy_timeout(handle, 1500)
    }
    deinit { sqlite3_close(handle) }

    struct Row {
        let statement: OpaquePointer
        func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    }

    func query<T>(_ sql: String, _ map: (Row) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw AgentShiftError("This version of T3 Code stores its data differently: \(String(cString: sqlite3_errmsg(handle)))")
        }
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw AgentShiftError("T3 Code’s database is busy: \(String(cString: sqlite3_errmsg(handle)))")
            }
        }
    }
}
