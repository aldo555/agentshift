import Foundation

/// What agents on this Mac waited for lately, and what would make them wait less.
public struct SlowdownReport: Codable, Sendable, Equatable {
    public struct Wait: Codable, Sendable, Equatable, Identifiable {
        public var kind: WaitKind
        public var seconds: Double
        public var id: String { kind.rawValue }
    }
    public struct Step: Codable, Sendable, Equatable, Identifiable {
        public var name: String
        public var project: String
        public var runs: Int
        /// How long one run usually takes.
        public var usual: Double
        public var seconds: Double
        public var id: String { project + "\n" + name }
    }
    /// The same checks, alone and next to others.
    public struct Overlap: Codable, Sendable, Equatable {
        public var timesLonger: Double
        public var lost: Double
    }
    public struct Total: Codable, Sendable, Equatable {
        public var count = 0
        public var seconds = 0.0
        /// Where most of it happened, or which steps.
        public var mostly: [String] = []
    }

    public var madeAt: Date
    public var days: Int
    public var agents: Int
    public var thinking: Double
    public var waits: [Wait]
    public var steps: [Step]
    public var overlap: Overlap?
    public var sleeping = Total()
    public var stopped = Total()
    public var summaries = Total()

    public var waiting: Double { waits.reduce(0) { $0 + $1.seconds } }
    /// How much of agents' time went to waiting, in percent.
    public var share: Int { waiting + thinking > 0 ? Int((waiting / (waiting + thinking) * 100).rounded()) : 0 }

    /// The big ones, and one line for the rest and for what has no better name.
    public var mainWaits: (shown: [Wait], rest: Double) {
        let shown = waits.filter { $0.seconds >= waiting * 0.02 && ![.small, .programs, .tools].contains($0.kind) }
        return (shown, waiting - shown.reduce(0) { $0 + $1.seconds })
    }
}

/// Something worth changing, with the words to ask an agent for it.
public struct SlowdownFinding: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var detail: String
    public var seconds: Double
    /// To paste into a thread. Nil when an agent can't help.
    public var request: String?
    /// AgentShift can do this one itself.
    public var turnsOnTurns = false
}

public struct Slowdowns: Sendable {
    /// How far back to look, unless asked otherwise.
    public static let days = 30
    static let file = "slowdowns.json"
    let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    public func last() -> SlowdownReport? { (try? Store(paths: paths).load(SlowdownReport.self, from: Self.file)) ?? nil }

    /// Takes a while the first time, and about a second after that.
    public func report(days: Int = Slowdowns.days, project: String? = nil, now: Date = Date()) throws -> SlowdownReport {
        let since = now.addingTimeInterval(-Double(days) * 86400)
        // Always reads the full month, so a shorter report doesn't throw away what's already been read.
        var digests = History(paths: paths).read(since: min(since, now.addingTimeInterval(-Double(Self.days) * 86400)))
        let names = Projects(paths: paths).names(digests.map(\.folder))
        if let project {
            let wanted = project.lowercased(), all = Set(names.values), exact = all.filter { $0.lowercased() == wanted }
            let chosen = exact.isEmpty ? all.filter { $0.lowercased().contains(wanted) } : exact
            guard !chosen.isEmpty else { throw AgentShiftError("No agent worked in a project called \(project).\(all.isEmpty ? "" : " There is \(all.sorted().joined(separator: ", ")).")") }
            digests.removeAll { !chosen.contains(names[$0.folder] ?? "") }
        }
        let report = Self.report(digests, names: names, days: days, since: since, now: now) { folder, script in
            // Older scripts aren't in the history, but the project still has them.
            (try? String(contentsOfFile: folder + "/" + script, encoding: .utf8)).map(Steps.opensBrowser) ?? false
        }
        if days == Self.days, project == nil { try? Store(paths: paths).save(report, to: Self.file) }
        return report
    }

    // MARK: Adding it up

    struct Key: Hashable { var project: String, step: String }
    struct Run { var call: History.Call, steps: [String], project: String, agent: Int }

    static func report(_ digests: [History.Digest], names: [String: String], days: Int, since: Date, now: Date, opensBrowser: (_ folder: String, _ script: String) -> Bool = { _, _ in false }) -> SlowdownReport {
        let from = since.timeIntervalSince1970
        var runs: [Run] = [], seen = Set<[Double]>(), waits: [WaitKind: Double] = [:], thinking = 0.0, agents = 0
        var summaries = SlowdownReport.Total()
        for (i, d) in digests.enumerated() {
            let project = names[d.folder] ?? "", before = runs.count
            // A thread that was continued in a new file can repeat the old one.
            for c in d.calls where c.start >= from && seen.insert([c.start, c.end]).inserted {
                runs.append(Run(call: c, steps: c.steps.compactMap { d.names.indices.contains($0) ? d.names[$0] : nil }, project: project, agent: i))
            }
            let thought = d.thinking.reduce(0) { $1.key >= Int(from / 86400) ? $0 + $1.value : $0 }
            thinking += thought
            for s in d.summaries where s.count == 2 && s[0] >= from { summaries.count += 1; summaries.seconds += s[1] }
            if runs.count > before || thought > 0 { agents += 1 }
        }

        var written: [String: Set<String>] = [:], folders: [String: Set<String>] = [:], kinds: [Key: WaitKind] = [:]
        for d in digests { written[names[d.folder] ?? "", default: []].formUnion(d.browserScripts); folders[names[d.folder] ?? "", default: []].insert(d.folder) }
        func kind(_ key: Key) -> WaitKind {
            if let known = kinds[key] { return known }
            var kind = key.step == History.web ? .web : key.step == History.tools ? .tools : WaitKind(step: key.step)
            if [.scripts, .oneOffs, .tests].contains(kind), key.step.contains(".") {
                let file = Steps.fileName(key.step.hasPrefix(Steps.saved) ? String(key.step.dropFirst()) : key.step)
                if written[key.project]?.contains(file) == true || key.step.contains("/") && folders[key.project, default: []].contains(where: { opensBrowser($0, key.step) }) { kind = .browser }
            }
            kinds[key] = kind
            return kind
        }

        // How long each step takes when it's the only one in a line. That's how a line with several is shared out.
        var alone: [Key: [Double]] = [:], anywhere: [String: [Double]] = [:]
        for r in runs where r.steps.count == 1 && r.call.loopedSleep == 0 {
            let seconds = max(0, r.call.own - r.call.sleep)
            alone[Key(project: r.project, step: r.steps[0]), default: []].append(seconds)
            anywhere[r.steps[0], default: []].append(seconds)
        }
        let known = alone.filter { $0.value.count >= 3 }.mapValues(average), general = anywhere.filter { $0.value.count >= 3 }.mapValues(average)

        var steps: [Key: (runs: Int, seconds: Double, shares: [Double])] = [:], sleeping: [String: Double] = [:], stopped: [String: Int] = [:]
        var stops = SlowdownReport.Total()
        for r in runs {
            let slept = min(r.call.sleep, r.call.own), left = r.call.own - slept
            var pause = slept
            let weights = r.steps.map { max(0.05, known[Key(project: r.project, step: $0)] ?? general[$0] ?? 3) }
            let all = weights.reduce(r.call.loopedSleep, +)
            if all == 0 { waits[.small, default: 0] += left }
            for (step, weight) in zip(r.steps, weights) {
                let share = left * weight / all, key = Key(project: r.project, step: step)
                waits[kind(key), default: 0] += share
                steps[key, default: (0, 0, [])].runs += 1
                steps[key]!.seconds += share
                steps[key]!.shares.append(share)
            }
            if all > 0 { pause += left * r.call.loopedSleep / all }
            if pause > 0 { waits[.sleeping, default: 0] += pause; sleeping[r.project, default: 0] += pause }
            if r.call.stopped {
                stops.count += 1; stops.seconds += r.call.own
                if let i = weights.indices.max(by: { weights[$0] < weights[$1] }), !Self.isThrowaway(r.steps[i]) { stopped[r.steps[i], default: 0] += 1 }
            }
        }
        if summaries.seconds > 0 { waits[.summaries] = summaries.seconds }
        stops.mostly = stopped.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key)

        let list = steps.compactMap { key, v -> SlowdownReport.Step? in
            // Throwaway scripts and other people's servers aren't something to speed up here.
            guard !Self.isThrowaway(key.step), ![.web, .tools, .services].contains(kind(key)), v.seconds >= 60 else { return nil }
            let times = alone[key].flatMap { $0.count >= 3 ? $0 : nil } ?? v.shares
            return .init(name: key.step, project: key.project, runs: v.runs, usual: times.sorted()[times.count / 2], seconds: v.seconds)
        }.sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) }
        let sleep = sleeping.values.reduce(0, +)
        return SlowdownReport(
            madeAt: now, days: days, agents: agents, thinking: thinking,
            waits: waits.map { .init(kind: $0.key, seconds: $0.value) }.filter { $0.seconds > 0 }.sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) },
            steps: Array(list.prefix(40)), overlap: overlap(runs),
            sleeping: .init(count: runs.count { $0.call.sleep + $0.call.loopedSleep > 0 }, seconds: sleep, mostly: sleeping.filter { $0.value > sleep * 0.4 && !$0.key.isEmpty }.sorted { $0.value > $1.value }.map(\.key)),
            stopped: stops, summaries: summaries)
    }

    static func isThrowaway(_ step: String) -> Bool { step.hasPrefix(Steps.saved) || step.hasSuffix(Steps.typed) }

    static func average(_ list: [Double]) -> Double { list.reduce(0, +) / Double(max(1, list.count)) }

    /// Compares the same tests, checks and builds with and without others running. Needs enough of both to say anything.
    static func overlap(_ runs: [Run]) -> SlowdownReport.Overlap? {
        let heavy = runs.filter { r in r.call.own > 2 && r.call.loopedSleep == 0 && r.steps.contains { WaitKind(step: $0).isHeavy } }.sorted { $0.call.start < $1.call.start }
        let longest = heavy.map { $0.call.end - $0.call.start }.max() ?? 0
        var groups: [[String]: (alone: [Double], beside: [Double])] = [:]
        for (i, r) in heavy.enumerated() {
            var others = 0.0
            func count(_ o: Run) {
                if o.agent != r.agent { others += max(0, min(o.call.end, r.call.end) - max(o.call.start, r.call.start)) }
            }
            var j = i - 1
            while j >= 0, heavy[j].call.start > r.call.start - longest { count(heavy[j]); j -= 1 }
            j = i + 1
            while j < heavy.count, heavy[j].call.start < r.call.end { count(heavy[j]); j += 1 }
            let average = others / max(0.001, r.call.end - r.call.start), key = [r.project] + r.steps.sorted()
            if average < 0.5 { groups[key, default: ([], [])].alone.append(r.call.own) } else if average >= 1 { groups[key, default: ([], [])].beside.append(r.call.own) }
        }
        var took = 0.0, expected = 0.0
        for g in groups.values where g.alone.count >= 5 && g.beside.count >= 5 {
            took += g.beside.reduce(0, +)
            expected += average(g.alone) * Double(g.beside.count)
        }
        guard expected > 600, took / expected >= 1.2 else { return nil }
        return .init(timesLonger: took / expected, lost: took - expected)
    }
}

/// Names for the folders agents worked in.
struct Projects {
    let paths: Paths

    func names(_ folders: [String]) -> [String: String] {
        let known = T3Code(paths: paths).snapshot().projects.map { ($0.title, Files.real($0.root)) }.sorted { $0.1.count > $1.1.count }
        return Dictionary(uniqueKeysWithValues: Set(folders).map { ($0, name($0, known)) })
    }

    func name(_ folder: String, _ known: [(String, String)]) -> String {
        guard !folder.isEmpty else { return "" }
        var path = Files.real(folder)
        // A worktree is a second copy of a project. Its folder can be gone by now.
        if let copy = path.range(of: "/.claude/worktrees/") { path = String(path[..<copy.lowerBound]) }
        if let git = try? String(contentsOfFile: path + "/.git", encoding: .utf8), let from = git.range(of: "gitdir: "), let to = git.range(of: "/.git/worktrees/") { path = Files.real(String(git[from.upperBound..<to.lowerBound])) }
        if let project = known.first(where: { Files.contains($0.1, path) }) { return project.0 }
        let copies = Files.real(paths.t3Home.appending(path: "worktrees").path) + "/"
        if path.hasPrefix(copies), let name = path.dropFirst(copies.count).split(separator: "/").first.map(String.init) {
            return known.first { ($0.1 as NSString).lastPathComponent == name }?.0 ?? name
        }
        if Steps.isTemporary(path) || path == Files.real(paths.home.path) { return "No project" }
        return (path as NSString).lastPathComponent
    }
}

// MARK: Words

extension Format {
    /// Rounded the way you'd say it: "24 hours", "4.6 hours", "12 minutes", "7 seconds".
    public static func spoken(_ seconds: Double) -> String {
        let (number, unit) = rounded(seconds)
        return "\(number) \(number == "1" ? unit : unit + "s")"
    }
    /// The same for a column of numbers: "24 h", "12 min", "7 s".
    public static func brief(_ seconds: Double) -> String {
        let (number, unit) = rounded(seconds)
        return "\(number) \(unit == "minute" ? "min" : String(unit.prefix(1)))"
    }
    private static func rounded(_ s: Double) -> (String, String) {
        let (n, unit) = s >= 3570 ? (s / 3600, "hour") : s >= 90 ? (s / 60, "minute") : (s, "second")
        return (n.formatted(.number.precision(.fractionLength(0...(n < 9.95 && unit != "minute" ? 1 : 0)))), unit)
    }
}

extension SlowdownReport {
    var period: String { days == 1 ? "the last day" : "the last \(days) days" }

    /// Biggest first. Small ones are left out, because nobody gets that time back by working on them.
    public func findings(takesTurns: Bool) -> [SlowdownFinding] {
        let enough = max(1800, waiting * 0.02)
        var list: [SlowdownFinding] = []
        if sleeping.seconds >= enough {
            let place = sleeping.mostly.isEmpty ? "" : ", mostly in \(sleeping.mostly.joined(separator: " and "))"
            list.append(.init(id: "sleep", title: "Agents wait longer than they need to",
                detail: "\(Format.spoken(sleeping.seconds).capitalizedFirst) went to fixed waits such as “sleep 30”\(place). Agents can check for the real signal instead and go on right away.", seconds: sleeping.seconds,
                request: "Agents on this Mac spent about \(Format.spoken(sleeping.seconds)) of \(period) in fixed waits such as `sleep 30`\(place). Add a short rule to the instructions agents read there: check for the real signal, such as a port that answers or a line in a log, and go on as soon as it’s there. Show me the wording before you add it."))
        }
        if let overlap, overlap.lost >= 1800 {
            let detail = "The same tests, checks and builds took \(overlap.timesLonger.formatted(.number.precision(.fractionLength(0...1)))) times as long while others were running. That cost about \(Format.spoken(overlap.lost))."
            list.append(.init(id: "overlap", title: "Heavy work slows other heavy work down",
                detail: detail + (takesTurns ? " They take turns now, so this should shrink." : " Agents can take turns with it."), seconds: overlap.lost, request: nil, turnsOnTurns: !takesTurns))
        }
        if stopped.count >= 5, stopped.seconds >= 1800 {
            let which = stopped.mostly.isEmpty ? "" : ", mostly \(stopped.mostly.map { "`\($0)`" }.formatted(.list(type: .and)))"
            list.append(.init(id: "stopped", title: "Commands run out of time",
                detail: "\(stopped.count.formatted()) commands were stopped at their time limit after \(Format.spoken(stopped.seconds)) of waiting\(which.replacingOccurrences(of: "`", with: "")). That work was lost.", seconds: stopped.seconds,
                request: "In \(period), \(stopped.count.formatted()) commands on this Mac were stopped at their time limit\(which). About \(Format.spoken(stopped.seconds)) of work was lost. Find out why they take that long, and suggest how to make them faster or run them in the background. Show me what you’d change before you change it."))
        }
        return list.sorted { $0.seconds > $1.seconds }
    }

    /// For the button at the top.
    public static let request = "Use agentshift_slowdowns to see what agents on this Mac wait for. Pick the few changes that would save the most time. Tell me what you’d change and about how much it would save, and wait for my OK."

    public func request(for step: Step) -> String {
        "Make `\(step.name)` faster in \(step.project). Agents ran it \(step.runs.formatted()) times in \(period) and waited about \(Format.spoken(step.seconds)) for it, usually \(Format.spoken(step.usual)) at a time. Measure first, then find what takes the time. Don’t make it check less. Show me what you’d change and what it saves before you change it."
    }

    /// For agents and the command line.
    public func text(takesTurns: Bool) -> String {
        guard agents > 0 else { return "There’s no agent history from \(period) on this Mac. AgentShift reads what Claude Code and Codex keep." }
        var out = ["In \(period), \(agents.formatted()) agents waited \(Format.spoken(waiting)), \(share)% of their time. The rest was thinking and writing."]
        let main = mainWaits
        out.append("What they waited for:\n" + (main.shown.map { "  \(Format.brief($0.seconds))  \($0.kind.title)" } + (main.rest > 60 ? ["  \(Format.brief(main.rest))  Everything else"] : [])).joined(separator: "\n"))
        let findings = findings(takesTurns: takesTurns)
        if !findings.isEmpty {
            out.append("Worth fixing:\n" + findings.map { "  \($0.title). \($0.detail)" + ($0.turnsOnTurns ? " Turn it on with the setting take_turns." : "") }.joined(separator: "\n"))
        }
        if summaries.count > 0 { out.append("Agents stopped \(summaries.count.formatted()) times to summarize, about \(Format.spoken(summaries.seconds / Double(summaries.count))) each. Tools they never use fill their memory sooner, which the setup check looks for.") }
        if !steps.isEmpty {
            out.append("Steps that took the most time in total:\n" + steps.prefix(25).map { "  \(Format.brief($0.seconds))  \($0.name)\($0.project.isEmpty ? "" : " in \($0.project)"), \($0.runs.formatted()) runs, usually \(Format.brief($0.usual))" }.joined(separator: "\n"))
        }
        out.append("How to read this: agents often put several steps in one command. That time is shared out by how long each step takes on its own, so the hours per step are estimates. Time a person took to approve a command isn’t counted. If the user wants agents to go faster, start with what saves the most, measure before and after, don’t make checks check less, and ask before changing a project.")
        return out.joined(separator: "\n\n")
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
