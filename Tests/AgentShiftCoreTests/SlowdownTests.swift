import Foundation
import Testing
@testable import AgentShiftCore

struct SlowdownTests {
    // MARK: Steps

    private func names(_ command: String) -> [String] { Steps(command).names }

    @Test func findsThePrograms() {
        #expect(names("cd app && npx tsc --noEmit 2>&1 | tail -5; pnpm run lint > /dev/null && pnpm --filter web test") == ["tsc", "pnpm lint", "pnpm test"])
        #expect(names("CI=1 timeout 590 npx playwright test -c x.ts") == ["playwright test"])
        #expect(names("/Applications/AgentShift.app/Contents/Helpers/agentshift run -- pnpm exec vitest run") == ["vitest"])
        #expect(names("node_modules/.bin/eslint . && ./scripts/check.sh && node --test && node --import tsx tools/live.ts") == ["eslint", "scripts/check.sh", "node --test", "tools/live.ts"])
        #expect(names("pnpm i && npm ci") == ["pnpm install", "npm install"])
        #expect(names("bash -lc 'cargo build --release && swift test'") == ["cargo build", "swift test"])
        #expect(names("git status; git -C x push; cat a | grep b") == ["git push"])
        #expect(names("") == [] && names("tsc 'unfinished") == ["tsc"] && names("$(") == [] && names("cat <<E") == [])
    }

    @Test func textIsNotAProgram() {
        #expect(names("echo 'run vitest; then jest' # pnpm build\necho \"tsc && x\"") == [])
        #expect(names("cat > notes.md <<'EOF'\npnpm build\nit's done\nEOF\npnpm lint") == ["pnpm lint"])
        #expect(names("x=$(curl -s https://a.b | jq .c)/d; echo \"$(gh pr view)\"") == ["curl", "gh pr"])
        #expect(names("go() { vitest run; }; go && go") == ["vitest"])
        #expect(names("case $x in a|b) tsc;; esac; echo $((1 + 2))") == ["tsc"])
        #expect(names("for f in jest mocha; do prettier $f; done; if tsc; then echo ok; fi") == ["prettier", "tsc"])
    }

    @Test func throwawayScriptsAreKeptApart() {
        #expect(names("python3 - <<'E'\nprint(1)\nE") == ["python3 script"])
        #expect(names("cd /private/tmp/x && node shot.mjs; node $S/look.mjs; $S/go.sh") == ["~shot.mjs", "~look.mjs", "~go.sh"])
        #expect(names("node -e 'require(\"playwright\")'") == [Steps.browser])
        let written = Steps("cat > $S/shot.mjs <<'E'\nimport { chromium } from 'playwright'\nE\nnode $S/shot.mjs")
        #expect(written.names == ["~shot.mjs"] && written.browserScripts == ["shot.mjs"])
        #expect(Steps("cat > $S/all.sh <<E\nnode shot.mjs\nE", known: ["shot.mjs"]).browserScripts == ["all.sh"])
    }

    @Test func tellsFixedWaitsFromLoops() {
        #expect(Steps("sleep 30; sleep 1.5; sleep 2m").sleep == 151.5)
        let loop = Steps("until grep -q done log; do sleep 5; done; tail log")
        #expect(loop.sleep == 0 && loop.loopedSleep == 5 && loop.names.isEmpty)
        #expect(Steps("while true; do sleep 1; done; sleep 9").sleep == 9)
    }

    @Test func groupsAnyoneCanRecognize() {
        let expected: [String: WaitKind] = [
            "vitest": .tests, "pnpm test": .tests, "cargo test": .tests, "node --test": .tests, "scripts/test-all.sh": .tests, "scripts/e2e.ts": .browser, "playwright test": .browser,
            "tsc": .checks, "pnpm typecheck": .checks, "cargo clippy": .checks, "eslint": .checks, "pnpm lint": .checks, "next build": .builds, "yarn build": .builds, "xcodebuild": .builds,
            "pnpm install": .installs, "curl": .services, "gh pr": .services, "psql": .databases, "git push": .git, "scripts/seed.ts": .scripts, "pnpm dev": .scripts,
            "~x.mjs": .oneOffs, "python3 script": .oneOffs, "ffmpeg": .programs, "latest-news/run.ts": .scripts,
        ]
        for (step, kind) in expected { #expect(WaitKind(step: step) == kind, "\(step)") }
    }

    // MARK: History

    private let start = 1_800_000_000.0
    private func stamp(_ s: Double) -> String { Date(timeIntervalSince1970: start + s).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    private func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes), as: UTF8.self) }
    private func call(_ at: Double, _ id: String, _ command: String, tool: String = "Bash", background: Bool = false, folder: String = "/code/shop") -> String {
        #"{"parentUuid":null,"message":{"model":"m","type":"message","role":"assistant","content":\#(json([["type": "tool_use", "id": id, "name": tool, "input": ["command": command, "run_in_background": background] as [String: Any]] as [String: Any]]))},"type":"assistant","timestamp":"\#(stamp(at))","cwd":"\#(folder)"}"#
    }
    private func result(_ at: Double, _ id: String, _ text: String = "ok", by source: String = "config", extra: String = "", folder: String = "/code/shop") -> String {
        #"{"parentUuid":null,"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(id)","type":"tool_result","content":\#(json([text]).dropFirst().dropLast())}]},"timestamp":"\#(stamp(at))","toolUseResult":{"stdout":""\#(extra)},"permissionDecision":{"decision":"accept","source":"\#(source)"},"cwd":"\#(folder)"}"#
    }
    private func read(_ lines: [String]) -> History.Digest { Data(lines.joined(separator: "\n").utf8).withUnsafeBytes { History.claude($0) } }

    @Test func readsClaudeCode() {
        let d = read([
            #"{"type":"api-request-blob","role":"assistant","timestamp":"\#(stamp(0))"}"#,
            #"{"parentUuid":null,"type":"user","message":{"role":"user","content":"Go"},"timestamp":"\#(stamp(0))","cwd":"/code/shop"}"#,
            call(10, "a", "vitest run"), result(25.5, "a", "text with \"timestamp\":\"2001-01-01T00:00:00.000Z\" in it"),
            call(30, "b", "sleep 5; tsc", background: true), result(30.1, "b"),
            call(40, "c", "pnpm build"), result(100, "c", extra: #","timedOutAfterMs":60000"#),
            call(110, "d", "rm -rf x"), result(900, "d", by: "user_temporary"),
            call(910, "e", "", tool: "Agent"), result(2000, "e"),
            #"{"parentUuid":null,"type":"system","subtype":"compact_boundary","timestamp":"\#(stamp(2100))","compactMetadata":{"trigger":"auto","durationMs":80000}}"#,
            "not json at all, but long enough to be looked at by the reader",
        ])
        #expect(d.folder == "/code/shop" && d.names == ["vitest", "pnpm build"])
        #expect(d.calls.map(\.own) == [15.5, 60, 0] && d.calls.map(\.stopped) == [false, true, false])
        #expect(d.calls[0].start == start + 10)
        // 10 before the first command, then 4.5, 9.9, 10 and 10.
        #expect(abs(d.thinking.values.reduce(0, +) - 44.4) < 0.01)
        #expect(d.summaries == [[start + 2100, 80]])
    }

    @Test func neverCountsASecondTwice() {
        let d = read([call(0, "a", "vitest"), call(0, "b", "tsc"), call(0, "c", "eslint"), result(4, "b"), result(10, "a"), result(12, "c"), call(20, "z", "jest"), result(9000, "z")])
        #expect(d.calls.map(\.own) == [4, 6, 2, 0])
    }

    @Test func readsCodex() {
        func event(_ at: Double, _ payload: String) -> String { #"{"timestamp":"\#(stamp(at))","ordinal":1,"type":"event_msg","payload":\#(payload)}"# }
        let d = Data([
            #"{"timestamp":"\#(stamp(0))","type":"session_meta","payload":{"id":"x","cwd":"/code/shop","base_instructions":"long"}}"#,
            event(0, #"{"type":"task_started","turn_id":"t","started":"0"}"#),
            event(30, #"{"type":"item_completed","turn_id":"t","item":{"type":"CommandExecution","command":["/bin/zsh","-lc","pnpm test"],"cwd":"file:///code/shop","duration":{"secs":20,"nanos":500000000}}}"#),
            event(50, #"{"type":"exec_command_end","command":["bash","-lc","tsc"],"cwd":"/code/shop","duration":{"secs":5,"nanos":0}}"#),
            event(100, #"{"type":"task_complete","turn_id":"t","last_agent_message":"done"}"#),
        ].joined(separator: "\n").utf8).withUnsafeBytes { History.codex($0) }
        #expect(d.folder == "/code/shop" && d.names == ["pnpm test", "tsc"] && d.calls.map(\.own) == [20.5, 5])
        #expect(d.thinking.values.reduce(0, +) == 74.5)
    }

    @Test func remembersWhatItRead() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), folder = home.appending(path: ".claude/projects/-code-shop")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "a.jsonl"), paths = Paths(home: home), history = History(paths: paths)
        try [call(0, "a", "vitest --secret-token=abc"), result(9.25, "a")].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let first = history.read(since: .distantPast)
        #expect(first.count == 1 && first[0].calls.first?.own == 9.25)
        #expect(history.read(since: .distantPast) == first)
        // Only names and times are kept, never what was typed.
        #expect(try !String(contentsOf: paths.support.appending(path: History.cacheFile), encoding: .utf8).contains("secret"))
        try [call(0, "a", "vitest"), result(9.25, "a"), call(20, "b", "tsc"), result(21, "b")].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(history.read(since: .distantPast)[0].calls.count == 2)
        #expect(history.read(since: Date().addingTimeInterval(60)).isEmpty)
        #expect(Slowdowns(paths: Paths(home: home.appending(path: "nobody"))).last() == nil)
    }

    // MARK: Report

    private func digest(_ folder: String, _ calls: [(Double, Double, [String])], sleep: Double = 0) -> History.Digest {
        var d = History.Digest()
        d.folder = folder
        d.calls = History.shared(calls.map { from, seconds, steps in
            var c = History.Call(start: start + from, end: start + from + seconds)
            c.steps = steps.map { d.place($0) }; c.sleep = sleep
            return c
        })
        return d
    }
    private func report(_ digests: [History.Digest]) -> SlowdownReport {
        Slowdowns.report(digests, names: ["/code/shop": "Shop", "/code/api": "Api"], days: 30, since: Date(timeIntervalSince1970: start), now: Date(timeIntervalSince1970: start + 86400))
    }

    @Test func sharesALineOutByWhatEachStepTakesAlone() throws {
        let alone = (0..<4).flatMap { i in [(Double(i) * 200, 90.0, ["vitest"]), (Double(i) * 200 + 100, 30.0, ["tsc"])] }
        let r = report([digest("/code/shop", alone + [(1000, 240, ["tsc", "vitest"])])])
        let vitest = try #require(r.steps.first { $0.name == "vitest" }), tsc = try #require(r.steps.first { $0.name == "tsc" })
        #expect(abs(vitest.seconds - 540) < 0.01 && abs(tsc.seconds - 180) < 0.01)
        #expect(vitest.usual == 90 && vitest.runs == 5 && vitest.project == "Shop" && r.waiting == 720)
        #expect(r.waits.map(\.kind) == [.tests, .checks] && r.agents == 1 && r.share == 100)
    }

    @Test func aContinuedThreadCountsOnce() {
        let one = digest("/code/shop", [(0, 100, ["tsc"])])
        #expect(report([one, one]).waiting == 100)
    }

    @Test func seesWorkThatSlowsOtherWorkDown() throws {
        let quiet = digest("/code/shop", (0..<6).map { (Double($0) * 1000, 200, ["vitest"]) })
        let busy = [digest("/code/shop", (10..<16).map { (Double($0) * 1000, 500, ["vitest"]) }), digest("/code/api", (10..<16).map { (Double($0) * 1000 - 1, 502, ["cargo build"]) })]
        let overlap = try #require(report([quiet] + busy).overlap)
        #expect(overlap.timesLonger == 2.5 && overlap.lost == 1800)
        #expect(report([quiet]).overlap == nil && report(busy).overlap == nil)
        let findings = report([quiet] + busy).findings(takesTurns: false)
        #expect(findings.map(\.id) == ["overlap"] && findings[0].turnsOnTurns && report([quiet] + busy).findings(takesTurns: true)[0].turnsOnTurns == false)
    }

    @Test func fixedWaitsSayWhere() throws {
        let r = report([digest("/code/shop", (0..<20).map { (Double($0) * 1000, 400, ["curl"]) }, sleep: 390)])
        let finding = try #require(r.findings(takesTurns: true).first)
        #expect(finding.id == "sleep" && finding.detail.contains("mostly in Shop") && finding.request?.contains("Shop") == true)
        #expect(r.waits.first?.kind == .sleeping && r.sleeping.seconds == 7800 && r.steps.isEmpty)
    }

    @Test func worktreesBelongToTheirProject() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), projects = Projects(paths: Paths(home: home)), known = [("Shop", "/code/shop")]
        #expect(projects.name("/code/shop/web", known) == "Shop" && projects.name("/code/shop/.claude/worktrees/x", known) == "Shop" && projects.name("/code/shopping", known) == "shopping")
        #expect(projects.name(home.path + "/.t3/worktrees/shop/fix-1", known) == "Shop" && projects.name(home.path + "/.t3/scratch/today", known) == "No project" && projects.name("", known) == "")
    }

    @Test func agentsGetItInWords() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), remote = Remote(paths: Paths(home: home)), server = MCPServer(remote: remote)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(try await server.call("agentshift_slowdowns", [:]).contains("no agent history"))
        await #expect(throws: AgentShiftError.self) { try await server.call("agentshift_slowdowns", ["days": 0]) }
        await #expect(throws: AgentShiftError.self) { try await server.call("agentshift_slowdowns", ["project": "nothing"]) }
        let text = report([digest("/code/shop", (0..<6).map { (Double($0) * 1000, 700, ["vitest"]) })]).text(takesTurns: true)
        #expect(text.contains("Tests") && text.contains("vitest in Shop, 6 runs") && !text.contains("Worth fixing"))
        #expect(Format.spoken(3600) == "1 hour" && Format.brief(90) == "2 min" && Format.spoken(1) == "1 second" && Format.brief(86400) == "24 h" && Format.brief(3599) == "1 h")
    }
}
