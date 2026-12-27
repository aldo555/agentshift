import Foundation
import IOKit.ps
import Testing
@testable import AgentShiftCore

/// Other kinds of Macs than the one the tests run on.
struct MachineTests {
    private func battery(_ now: Int, provider: String = kIOPSBatteryPowerValue, display: Bool = false) -> PowerState {
        PowerState.from([[kIOPSTypeKey: "UPS", kIOPSCurrentCapacityKey: 5], [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: now, kIOPSMaxCapacityKey: 100]], provider: provider, hasOtherDisplay: display)
    }

    @Test func desktopsNeedNoPowerAdvice() {
        #expect(PowerState.from([], provider: kIOPSACPowerValue, hasOtherDisplay: true) == PowerState())
        let backup = PowerState.from([[kIOPSTypeKey: "UPS", kIOPSCurrentCapacityKey: 5, kIOPSMaxCapacityKey: 100]], provider: "UPS Power", hasOtherDisplay: true)
        #expect(!backup.hasBattery && backup.advice == nil && backup.text == nil && backup.canStayAwake)
    }

    @Test func laptopsSayWhatWouldCutAShiftShort() {
        #expect(battery(64).text == "On battery, 64%" && battery(64).canStayAwake)
        #expect(battery(64).advice?.contains("Plug this Mac in") == true)
        #expect(!battery(20).canStayAwake && battery(21).canStayAwake)
        #expect(battery(20).advice?.contains("20%") == true)
        let plugged = battery(12, provider: kIOPSACPowerValue)
        #expect(plugged.canStayAwake && plugged.advice?.contains("lid open") == true)
        #expect(battery(80, provider: kIOPSACPowerValue, display: true).advice == nil)
    }

    @Test func findsTailscaleAndTheHomeAddress() {
        let list = [NetworkAddress(interface: "lo0", ip: "127.0.0.1"), .init(interface: "utun3", ip: "10.8.0.2"), .init(interface: "en10", ip: "192.168.1.9"), .init(interface: "en0", ip: "192.168.1.5"), .init(interface: "en5", ip: "169.254.3.4")]
        #expect(!NetworkAddress.hasTailscale(list))
        #expect(NetworkAddress.home(list) == "192.168.1.5")
        #expect(NetworkAddress.hasTailscale(list + [.init(interface: "utun4", ip: "100.101.2.3")]))
        // Some internet providers hand out the same range on the normal network.
        #expect(!NetworkAddress.hasTailscale([.init(interface: "en0", ip: "100.101.2.3"), .init(interface: "utun1", ip: "100.128.0.1")]))
        #expect(NetworkAddress.current().contains { $0.ip == "127.0.0.1" })
    }

    @Test func remoteAccessAcceptsTailscale() {
        let setup = Setup(paths: Paths(home: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        var snap = T3Snapshot(state: .running)
        snap.serverPID = 1
        #expect(setup.tunnel(snap, tailscale: false).status == .attention)
        #expect(setup.tunnel(snap, tailscale: true).status == .unknown)
        snap.tunnelConnected = true
        #expect(setup.tunnel(snap, tailscale: false).status == .good)
        #expect(setup.tunnel(T3Snapshot(state: .notRunning), tailscale: true).status == .attention)
    }

    @Test func fileVaultCanStayOn() {
        let ready = Setup.fileVault(screen: true, ssh: true, address: "192.168.1.5")
        #expect(ready.status == .good && ready.detail.contains("ssh \(NSUserName())@192.168.1.5"))
        let half = Setup.fileVault(screen: true, ssh: false, address: "x")
        #expect(half.status == .attention && half.steps[0].contains("Remote Login") && !half.steps[0].contains("Screen Sharing"))
        #expect(Setup.fileVault(screen: false, ssh: false, address: "x").steps[0].contains("Remote Login and Screen Sharing"))
        #expect(half.headline != half.title)
    }

    @Test func tellsIntelProgramsApart() throws {
        let intel: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 7, 0, 0, 1], arm: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 1]
        #expect(IntelOnly.processors(intel) == [IntelOnly.intel] && IntelOnly.processors(arm) == [IntelOnly.arm])
        #expect(IntelOnly.processors(Array("#!/bin/sh\necho".utf8)).isEmpty && IntelOnly.processors([0xCF]).isEmpty)
        // Cut off in the middle of its list.
        #expect(IntelOnly.processors([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2, 1, 0, 0, 7]).count == 1)
        #expect(!IntelOnly.check("/usr/bin/true") && !IntelOnly.check("/no/such/file"))
        let file = FileManager.default.temporaryDirectory.appending(path: "intel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(intel).write(to: file)
        #expect(IntelOnly.check(file.path))
        #expect(Setup.intelTools([]) == nil)
        #expect(Setup.intelTools(["Homebrew", "Node"])?.detail.hasPrefix("Homebrew and Node are made for Intel Macs. They run slower") == true)
        #expect(Setup.intelTools(["Node"])?.steps[0].contains("replace the Intel version of Node on this Mac with an Apple silicon one") == true)
    }

    @Test func agentsAreToldWhatTheyCanDo() throws {
        let intel = try #require(Setup.intelTools(["Node"])), vault = Setup.fileVault(screen: false, ssh: false, address: "x")
        #expect(Remote.text([intel]).contains("An agent can do this once the user agrees"))
        #expect(Remote.text([vault]).contains("Only the user can do this one"))
    }

    // MARK: Helpers

    private let now = Date()
    private func p(_ pid: Int32, _ parent: Int32, _ path: String, _ arguments: String = "", mb: Int64 = 0, age: TimeInterval = 600) -> ProcInfo {
        ProcInfo(pid: pid, parent: parent, started: now.addingTimeInterval(-age), path: path, arguments: arguments.split(separator: " ").map(String.init), memory: mb * 1_000_000)
    }

    @Test func addsUpWhatEachAgentStarts() throws {
        let table = ProcessTable([
            p(1, 0, "/T3 Code"),
            p(10, 1, "/bin/claude", mb: 400), p(20, 1, "/bin/claude", mb: 400),
            p(11, 10, "/bin/node", "npm exec @acme/server-slack@latest", mb: 100, age: 598), p(12, 11, "/bin/node", "node /x/node_modules/@acme/server-slack/dist/index.js", mb: 60, age: 597),
            p(21, 20, "/bin/node", "npm exec @acme/server-slack@latest", mb: 100, age: 598), p(22, 21, "/bin/node", "node x", mb: 60, age: 597),
            p(13, 10, "/bin/python3.12", "/usr/bin/python3.12 /x/bin/mcp-server-fetch", mb: 80, age: 599),
            // Not helpers: a small watcher, a build the agent started later, and an agent that only just opened.
            p(14, 10, "/bin/sh", "/bin/sh -c read", mb: 2, age: 600), p(15, 10, "/bin/node", "node build.js", mb: 900, age: 200),
            p(30, 1, "/bin/claude", mb: 400, age: 20), p(31, 30, "/bin/node", "npm exec big", mb: 900, age: 19),
            // An agent outside T3 Code.
            p(40, 0, "/bin/claude"), p(41, 40, "/bin/node", "npm exec other", mb: 900, age: 599),
        ], takenAt: now)
        let h = try #require(AgentHelpers.measure(table, server: 1))
        #expect(h.names == ["server-slack", "mcp-server-fetch"])
        #expect(h.perAgent == 200_000_000)
        #expect(h.isHeavy(memory: 16_000_000_000) && !h.isHeavy(memory: 36_000_000_000))
        #expect(Setup.helpers(h, memory: 36_000_000_000) == nil)
        #expect(Setup.helpers(h, memory: 8_000_000_000)?.detail.contains("server-slack and mcp-server-fetch") == true)
        #expect(AgentHelpers.measure(ProcessTable([p(1, 0, "/T3 Code")], takenAt: now), server: 1) == nil)
    }

    @Test func countsCodexOnce() throws {
        let table = ProcessTable([p(1, 0, "/T3 Code"), p(10, 1, "/bin/codex"), p(11, 10, "/bin/codex", age: 599), p(12, 11, "/bin/uvx", "uvx mcp-server-git", mb: 50, age: 598)], takenAt: now)
        // The inner one starts the helpers, so they still have to be found.
        let h = try #require(AgentHelpers.measure(table, server: 1))
        #expect(h.perAgent == 50_000_000 && h.names == ["mcp-server-git"])
    }

    // MARK: Ignoring

    @Test func ignoredItemsStopCounting() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agentshift-ignore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let remote = Remote(paths: Paths(home: home))
        // Without T3 Code in this home folder, "t3" is always a problem.
        #expect(try await remote.ignore(["t3"], true).contains("doesn’t count"))
        #expect(remote.modes.preferences().ignoredChecks == ["t3"])
        let check = try #require(await Setup(paths: Paths(home: home)).checks(preferences: remote.modes.preferences()).first { $0.id == "t3" })
        #expect(check.status == .attention && check.ignored && !check.needsFixing)
        #expect(Remote.text([check]).contains("chose to ignore") && !Remote.text([check]).contains("FIX"))
        await #expect(throws: AgentShiftError.self) { try await remote.ignore(["t3"], true) }
        // Asking for it by name still works.
        #expect(try await remote.fix(["t3"]).contains("Install T3 Code"))
        _ = try await remote.ignore(["t3"], false)
        #expect(remote.modes.preferences().ignoredChecks.isEmpty)
        await #expect(throws: AgentShiftError.self) { try await remote.ignore(["t3"], false) }
    }

    @Test func oldSettingsStillLoad() throws {
        #expect(try JSONDecoder().decode(Preferences.self, from: Data(#"{"keepAwake":false}"#.utf8)).ignoredChecks.isEmpty)
    }
}
