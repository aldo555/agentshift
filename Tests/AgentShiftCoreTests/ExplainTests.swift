import Foundation
import Testing
@testable import AgentShiftCore

struct ExplainTests: Sendable {
    let paths: Paths, root: String
    init() throws { paths = try temporaryPaths(); root = paths.home.path + "/shop" }

    @Sendable func idle() -> UsageContext { UsageContext(t3: T3Snapshot(state: .notRunning), table: ProcessTable([])) }
    func item(_ action: CleanupItem.Action, _ category: CleanupItem.Category = .caches, title: String = "x", safety: CleanupItem.Safety = .safe) -> CleanupItem {
        CleanupItem(id: "x", category: category, title: title, detail: "Used today", bytes: 1, safety: safety, action: action)
    }
    func text(_ item: CleanupItem, _ label: String) -> String { item.facts.first { $0.label == label }?.text ?? "" }

    // MARK: Nobody loses anything the app didn't mention

    @Test func keepsTheLoginsOfTheBrowserAgentsUse() async throws {
        let folder = paths.home.path + "/Library/Caches/ms-playwright"
        for file in ["chromium-1243/app", "chromium_headless_shell-1243/app", "webkit-2359/app", "ffmpeg-1011/ffmpeg"] { try write("x", folder + "/" + file) }
        let profiles = ["mcp-chrome/Default/Cookies", "mcp-chrome-1a2b3c/Default/Login Data", "mcp-msedge-123456/Default/Cookies", "notes.txt"]
        for file in profiles { try write("login", folder + "/" + file) }
        let browsers = item(.emptyCache("Library/Caches/ms-playwright"), safety: .review)
        let size = await CleanupScanner(paths: paths, preferences: Preferences()).measure([browsers])[0].bytes
        #expect(size == 4 * 4096, "counts only what goes")
        let r = try await Cleaner(paths: paths, context: idle).clean([browsers])
        #expect(r.cleaned.count == 1)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder)) == ["mcp-chrome", "mcp-chrome-1a2b3c", "mcp-msedge-123456", "notes.txt"])
        for file in profiles { #expect(FileManager.default.fileExists(atPath: folder + "/" + file)) }
        #expect(text(browsers, "What stays").contains("logins agents saved"))
    }

    @Test func leavesACacheAloneWhileAProgramRunsFromIt() async throws {
        let folder = paths.home.path + "/.cache/uv"
        try write("x", folder + "/archive/tool/bin/server.py")
        let program = ProcInfo(pid: 9, parent: 5, started: Date(), path: "/usr/bin/python3", arguments: ["python3", Files.real(folder) + "/archive/tool/bin/server.py"])
        let busy = UsageContext(t3: T3Snapshot(state: .notRunning), table: ProcessTable([program]))
        let r = try await Cleaner(paths: paths, context: { busy }).clean([item(.emptyCache(".cache/uv"))])
        #expect(r.cleaned.isEmpty && r.skipped.first?.reason.hasSuffix("is using it") == true)
        #expect(CleanupScanner(paths: paths, preferences: Preferences()).caches(busy).first?.verdict == .inUse)
        #expect(FileManager.default.fileExists(atPath: folder + "/archive"))
    }

    // MARK: How a project comes back

    @Test func saysHowToGetEachFolderBack() throws {
        for file in ["package.json", "pnpm-lock.yaml", "mobile/package.json", "mobile/pnpm-lock.yaml", "mobile/ios/Podfile", "mobile/ios/Podfile.lock", "packages/ui/package.json"] { try write("{}", root + "/" + file) }
        let folders = ["mobile/ios/Pods", "packages/ui/node_modules", "mobile/node_modules", "node_modules", ".next"].map { root + "/" + $0 }
        let rebuild = Rebuild(project: root, folders: folders)
        #expect(rebuild.isSure)
        #expect(rebuild.sentence == "Run pnpm install in the project and mobile, then pod install in mobile/ios, or ask an agent to.")
        var project = item(.deleteBuildFolders(project: root, folders: folders), .projects)
        project.rebuild = rebuild
        project.sizes = [1_000_000, 2_000_000_000, 1_000_000_000, 5_000_000_000, 300_000_000]
        #expect(text(project, "What goes") == ["3 node_modules folders (\(Format.bytes(8_000_000_000)))", ".next (\(Format.bytes(300_000_000)))", "Pods (\(Format.bytes(1_000_000)))"].formatted(.list(type: .and)) + ", in \(root)")
        #expect(text(project, "Getting it back").hasSuffix("You get the same versions as now. The next build makes .next again."))
        #expect(text(project, "Worth knowing").isEmpty)
        #expect(project.location(home: "/") == root + "/node_modules")
    }

    @Test(arguments: [("yarn.lock", "yarn install"), ("bun.lock", "bun install"), ("package-lock.json", "npm install")])
    func namesTheRightTool(_ lock: String, _ command: String) throws {
        try write("{}", root + "/" + lock)
        #expect(Rebuild(project: root, folders: [root + "/node_modules"]).steps == [.init(command: command, folder: "", locked: true)])
    }

    @Test func neverLooksForALockFileOutsideTheProject() throws {
        try write("{}", paths.home.path + "/yarn.lock")
        try write("{}", root + "/package.json")
        let rebuild = Rebuild(project: root, folders: [root + "/node_modules"])
        #expect(!rebuild.isSure)
        var project = item(.deleteBuildFolders(project: root, folders: [root + "/node_modules"]), .projects)
        project.rebuild = rebuild
        #expect(text(project, "Worth knowing").contains("newer ones"))
    }

    @Test func warnsAboutPrivatePackages() throws {
        try write("{}", root + "/yarn.lock")
        let folders = [root + "/node_modules"]
        try write("registry=https://registry.npmjs.org/\n# @old:registry=https://old.example.com\n//npm.acme.dev/:_authToken=secret\n", root + "/.npmrc")
        #expect(Rebuild(project: root, folders: folders).isSure)
        try write("//npm.acme.dev/:_authToken=secret\n@acme:registry=https://npm.acme.dev/x/\n", root + "/.npmrc")
        var project = item(.deleteBuildFolders(project: root, folders: folders), .projects)
        project.rebuild = Rebuild(project: root, folders: folders)
        #expect(project.rebuild?.privateSource == "npm.acme.dev" && project.rebuild?.isSure == false)
        #expect(text(project, "Worth knowing").contains("npm.acme.dev") && !project.facts.contains { $0.text.contains("secret") })
    }

    // MARK: Verdicts

    @Test func everyItemGetsACompleteAnswer() {
        let caches = CleanupScanner.cacheList.map { item(.emptyCache($0.path), title: $0.title, safety: $0.safety) }
        let programs = [Leftovers.Kind.agent, .browser, .mcp, .emulator, .devServer, .buildHelper].map { item(.stop(ProcRef(pid: 1, started: Date())), .processes, title: $0.rawValue) }
        let rest = [item(.prunePnpm), item(.deleteBuildFolders(project: "/p", folders: ["/p/node_modules"]), .projects), item(.removeWorktree(repo: "/p", path: "/w"), .worktrees, safety: .review),
                    item(.deleteSimulator("a"), .simulators, safety: .review), item(.deleteRuntime("a"), .simulators, safety: .review), item(.shutDownSimulator("a"), .simulators)]
        for i in caches + programs + rest {
            #expect(i.facts.count >= 4 && i.facts.contains { $0.label == "What stays" }, "\(i.title)")
            #expect(Set(i.facts.map(\.label)).count == i.facts.count, "\(i.title)")
            // "What goes" ends in a path, so it has no period.
            for line in i.facts.filter({ $0.label != "What goes" }).map(\.text) + [i.answer] { #expect(line.hasSuffix(".") && !line.contains(".."), "\(i.title): \(line)") }
            #expect(i.answer.count <= 75, "\(i.title): \(i.answer.count)")
        }
        #expect(Set(programs.map(\.verdict)) == [.stops] && caches.allSatisfy { $0.verdict == ($0.safety == .safe ? .safe : .soon) })
        #expect(rest.map(\.verdict) == [.safe, .safe, .soon, .gone, .soon, .stops])
        var busy = rest[0]
        busy.blocked = "pnpm is running"
        #expect(busy.verdict == .inUse && busy.answer == "pnpm is running.")
    }

    @Test func confirmationNamesWhatHurts() {
        let safe = item(.emptyCache("Library/Caches/Yarn")), soon = item(.deleteBuildFolders(project: "/p", folders: []), .projects, title: "Shop", safety: .review)
        let gone = item(.deleteSimulator("a"), .simulators, title: "iPhone 17", safety: .review), stops = item(.stop(ProcRef(pid: 1, started: Date())), .processes)
        #expect([safe].confirmation.hasPrefix("This is downloads and old builds") && ![safe].confirmation.contains("wait") && [safe].confirmation.contains("not moved to the Trash"))
        #expect([safe, soon].confirmation.contains("before you can use Shop again"))
        #expect([safe, gone].confirmation.hasPrefix("Gone for good: the apps and data in iPhone 17.") && [safe, gone].confirmation.contains("The rest is downloads"))
        #expect(![gone].confirmation.contains("comes back"))
        #expect([stops].confirmation == "1 program stops.\n\nAnything in use is skipped.")
        #expect([safe, gone].promise == "Some of this can’t be undone." && [stops].promise == "Stops programs. Nothing is deleted." && [CleanupItem]().promise == nil)
    }

    // MARK: For agents, and older reports

    @Test func agentsCanAskAboutOneItem() async throws {
        try write("{}", root + "/pnpm-lock.yaml")
        // As saved by an earlier version, without sizes or how to rebuild.
        let project = CleanupItem(id: "project:shop", category: .projects, title: "Shop", detail: "Used today", bytes: 5, safety: .review, action: .deleteBuildFolders(project: root, folders: [root + "/node_modules"]))
        try Store(paths: paths).save(CleanupReport(scannedAt: Date(), items: [project, item(.emptyCache("Library/Caches/Yarn"), title: "Yarn downloads")], notes: []), to: CleanupScanner.reportFile)
        #expect(!(try String(contentsOf: paths.support.appending(path: CleanupScanner.reportFile), encoding: .utf8)).contains("rebuild"))
        let remote = Remote(paths: paths), answer = try remote.explain(["project:shop"])
        #expect(answer.contains("Run pnpm install in the project") && answer.contains("What stays: Your code"))
        #expect(throws: AgentShiftError.self) { try remote.explain(["nope"]) }
        let scan = Remote.text(try #require(CleanupScanner(paths: paths, preferences: Preferences()).lastReport()))
        #expect(scan.contains("Safe to delete:") && scan.contains("(ask the user first)") && scan.contains("[project:shop]"))
        do { _ = try await remote.clean(["project:shop"], confirmed: false); Issue.record("cleaned without asking") }
        catch { #expect(error.localizedDescription.contains("What stays: Your code")) }
    }

    // MARK: Fixes

    @Test func connectorFixSaysWhatItDoes() {
        let list = ["mcp__claude_ai_Linear__a", "mcp__claude_ai_Linear__b", "mcp__claude_ai_Gmail__a", "mcp__claude_ai_Google_Drive__a"]
        #expect(Connectors.names(list) == ["Linear", "Gmail", "Google Drive"])
        func unused(_ title: String) -> Connectors.Unused { .init(project: T3Project(id: title, title: title, root: "/" + title, lastActivity: nil), agents: 1000, tools: 1080, names: ["Vercel", "Resend", "Linear", "Figma", "Asana", "Gmail"]) }
        let two = Setup.connectors([unused("A"), unused("B")]), one = Setup.connectors([unused("A")])
        #expect(two.headline == "A and B don’t need connectors" && one.headline == "A doesn’t need connectors")
        #expect(two.detail.contains("such as Gmail and Linear. ") && two.detail.contains("Nothing is deleted."))
        #expect(two.facts.map(\.label) == ["After this", "Stays the same", "If you need one"])
        #expect(two.facts[0].text.contains("without \(["Vercel", "Resend", "Linear", "Figma", "2 more"].formatted(.list(type: .and)))."))
    }

    @Test func everyFixAgentShiftDoesIsExplained() async {
        let ids = ["sleep", "autorestart", "display", "lowpower", "updates"]
        let admin = ids.map { SetupCheck($0, .unattended, $0, .attention, "", fix: .admin([["/usr/bin/pmset"]], undo: [])) }
        let others: [SetupCheck.Fix] = [.openAtLogin, .keepT3CodeRunning, .stopT3CodeNap, .install([["/opt/homebrew/bin/brew", "install", "gh"]])]
        for check in admin + others.map({ SetupCheck("x", .agents, "x", .attention, "", fix: $0) }) { #expect(check.changes.map(\.label) == ["After this", "Stays the same", "To undo it"], "\(check.id)") }
        #expect(SetupCheck("x", .agents, "x", .good, "", fix: .openAtLogin).changes.isEmpty)
        for check in await Setup(paths: paths).checks(preferences: Preferences()) where check.needsFixing && check.isAutomatic { #expect(!check.facts.isEmpty, "\(check.id)") }
    }
}
