import Foundation
import AgentShiftCore

let help = """
AgentShift hands this Mac to your agents, then gives it back.

  agentshift status [--json]      What’s running, and who has this Mac
  agentshift preview              What a shift would close and keep
  agentshift start                Start a shift: close what agents don’t need
  agentshift end                  End the shift and reopen your apps
  agentshift keep <app>           Keep an app open during shifts
  agentshift close <app>          Close an app during shifts
  agentshift automatic <app>      Let AgentShift decide about an app again
  agentshift run -- <command>     Run a build, check or tests, taking turns with others
  agentshift settings             Every setting and what it does
  agentshift set <name> <value>   Change a setting, such as: set automatic_shifts on
  agentshift scan                 Look for things to clean up. Changes nothing
  agentshift explain <id> …       What something is, what goes and what stays
  agentshift clean --safe         Clean everything the last scan marked safe
  agentshift clean <id> …         Clean specific items from the last scan
  agentshift setup                Check this Mac is ready to run without you
  agentshift fix <id> …           Fix something setup found, or: fix all
  agentshift github-key           Give this Mac its own GitHub key, instead of 1Password
  agentshift put-back <id> …      Undo a fix
  agentshift ignore <id> …        Stop listing something setup found
  agentshift unignore <id> …      List it again
  agentshift slowdowns            What agents waited for in the last 30 days
  agentshift slowdowns <project> --days 7
  agentshift log                  What AgentShift has done
  agentshift update               Look for a new version and install it
  agentshift version              Which version this is
  agentshift mcp                  Let agents use AgentShift (run by T3 Code)
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let remote = Remote()
let rest: [String] = arguments.dropFirst().filter { !$0.hasPrefix("--") }

/// For agents: the password comes in through a file, so it never appears in a command.
func password() -> Data? {
    guard arguments.contains("--password-stdin") else { return nil }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let line = data.prefix { $0 != 0x0A && $0 != 0x0D }
    if line.isEmpty { fail("The password was empty.") }
    return Data(line)
}

do {
    switch arguments.first {
    case "run":
        // Everything after "run" belongs to the command, including its own options.
        let command = Array(arguments.dropFirst().first == "--" ? arguments.dropFirst(2) : arguments.dropFirst())
        guard !command.isEmpty else { fail("Say what to run, such as: agentshift run -- pnpm typecheck") }
        exit(Turns(paths: remote.paths).run(command, enabled: remote.modes.preferences().takeTurns) { FileHandle.standardError.write(Data("agentshift: \($0)\n".utf8)) })
    case "status":
        let s = await remote.status()
        if arguments.contains("--json") {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            e.dateEncodingStrategy = .iso8601
            print(String(decoding: try e.encode(s), as: UTF8.self))
        } else {
            print(s.onShift ? "\(s.name) is on shift, for \(Format.duration(Date().timeIntervalSince(s.onShiftSince ?? Date())))" : "\(s.name) is yours")
            if !s.closedApps.isEmpty { print("Closed apps: \(s.closedApps.joined(separator: ", "))") }
            if let freed = s.freed { print("Freed: \(freed)") }
            for effect in s.alsoThisShift { print("  \(effect.what): \(effect.result ?? "")") }
            print("T3 Code: \(s.t3Code)")
            for a in s.agents { print("  \(a.status): \(a.title)\(a.project.map { " (\($0))" } ?? ""), \(a.uses)") }
            if s.agents.isEmpty { print("  No agents working") }
            if !s.paused.isEmpty { print("Paused: \(s.paused.joined(separator: ", "))") }
            if !s.busiest.isEmpty { print("Busiest: \(s.busiest.joined(separator: "; "))") }
            let heavy = s.heavyJobs
            if !heavy.running.isEmpty { print("Heavy jobs: \(heavy.running.joined(separator: "; "))") }
            if heavy.today > 0 { print("Heavy jobs today: \(heavy.today), \(heavy.waitedToday) waited for a turn") }
            print("Slowed down by: \(s.slowedBy.joined(separator: " "))")
            if s.onShift, !s.appIsOpen { print("The AgentShift app isn’t open, so this Mac may fall asleep") }
            if let power = s.power { print(power) }
            print("CPU \(s.cpuPercent)%, memory \(s.memoryUsed) of \(s.memoryTotal), \(s.diskFree) free")
            if let c = s.canClean { print("Can clean \(c)") }
        }
    case "preview": print(await remote.planText())
    case "start": print(try await remote.start())
    case "end": print(try await remote.end())
    case "keep", "close", "automatic":
        guard !rest.isEmpty else { fail("Say which app.") }
        print(try await remote.choose(Remote.Choice(rawValue: arguments[0])!, for: rest.joined(separator: " ")))
    case "settings": print(remote.settingsText())
    case "set":
        guard rest.count == 2 else { fail("Say which setting and its new value, such as: agentshift set automatic_shifts on") }
        print(try remote.change([rest[0]: rest[1]]))
    case "scan": print(Remote.text(await CleanupScanner(paths: remote.paths, preferences: remote.modes.preferences()).scan()))
    case "explain": print(try remote.explain(rest))
    case "clean":
        if arguments.contains("--safe") {
            guard let report = CleanupScanner(paths: remote.paths, preferences: remote.modes.preferences()).lastReport() else { fail("Run agentshift scan first.") }
            guard !report.safeItems.isEmpty else { print("Nothing safe to clean in the last scan."); exit(0) }
            print(try await remote.clean(Set(report.safeItems.map(\.id)), confirmed: false))
        } else { print(try await remote.clean(Set(rest), confirmed: true)) }
    case "setup": print(Remote.text(await Setup(paths: remote.paths).checks(preferences: remote.modes.preferences())))
    case "fix": print(try await remote.fix(rest, password: password()))
    case "github-key": print(try remote.githubKey { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
    case "put-back": print(try remote.putBack(rest, password: password()))
    case "ignore", "unignore": print(try await remote.ignore(rest, arguments[0] == "ignore"))
    case "slowdowns":
        let at = arguments.firstIndex(of: "--days"), days = at.flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil }
        if at != nil, days == nil { fail("Say how many days, such as: agentshift slowdowns --days 7") }
        let project = arguments.enumerated().dropFirst().filter { $0.offset != at && $0.offset != at.map { $0 + 1 } }.map(\.element).joined(separator: " ")
        print(try remote.slowdowns(days: days ?? 30, project: project.isEmpty ? nil : project))
    case "log": print(remote.logText(30))
    case "update": print(try await remote.update())
    case "mcp": await MCPServer(remote: remote).run()
    case "version", "--version": print(AgentShift.version)
    case nil, "help", "--help", "-h": print(help)
    default: fail("AgentShift doesn’t know \"\(arguments[0])\".\n\n\(help)")
    }
} catch { fail(error.localizedDescription) }
