import Foundation

/// The programs one command line starts. Agents chain many in a line, and rarely type the same line twice,
/// so "vitest" or "pnpm build" says more than the line itself.
struct Steps: Equatable {
    /// Without small tools such as cat and grep, which take almost no time.
    var names: [String] = []
    /// Seconds of `sleep` that pass exactly once.
    var sleep = 0.0
    /// Seconds of `sleep` each time around a loop.
    var loopedSleep = 0.0

    /// Scripts this line writes that open a browser. The line that runs them later may be another one.
    var browserScripts: [String] = []

    /// Throwaway scripts: typed right into the command, or saved in a temporary folder.
    static let typed = " script", saved = "~", browser = "browser" + typed

    /// `temporary` means the command runs in a folder for throwaway files.
    /// `known` are scripts already seen to open a browser, for scripts that only start one of those.
    init(_ command: String, temporary: Bool = false, known: Set<String> = [], depth: Int = 0) {
        let (parts, functions, documents) = Self.split(command)
        let browsing = Set(documents.filter { d in Self.opensBrowser(d.text) || known.contains { d.text.contains($0) } }.map(\.part))
        var temporary = temporary
        for (i, part) in parts.enumerated() {
            if browsing.contains(i), let sign = part.words.firstIndex(where: { $0 == ">" || $0 == ">>" || $0 == "tee" }), sign + 1 < part.words.count {
                browserScripts.append(Self.fileName(part.words[sign + 1]))
                continue
            }
            let words = Self.unwrap(part.words)
            guard let first = words.first, !functions.contains(first) else { continue }
            let rest = Array(words.dropFirst()), program = first.split(separator: "/").last.map(String.init) ?? first
            if first == "cd", let folder = rest.first { temporary = Self.isTemporary(folder); continue }
            if program == "sleep" {
                let seconds = Self.seconds(rest.first)
                if part.looped { loopedSleep += seconds } else { sleep += seconds }
            } else if ["bash", "sh", "zsh"].contains(program), depth < 3, let i = rest.firstIndex(where: { $0.hasPrefix("-") && $0.hasSuffix("c") }), i + 1 < rest.count {
                let inner = Steps(rest[i + 1], temporary: temporary, known: known, depth: depth + 1)
                add(inner.names)
                if part.looped { loopedSleep += inner.sleep } else { sleep += inner.sleep }
                loopedSleep += inner.loopedSleep
            } else if var name = Self.name(words, temporary: temporary) {
                if name.hasSuffix(Self.typed), browsing.contains(i) || words.contains(where: { Self.opensBrowser($0) }) { name = Self.browser }
                add([name])
            }
        }
    }

    private mutating func add(_ new: [String]) { for n in new where !names.contains(n) { names.append(n) } }

    // MARK: Reading a command line

    struct Part { var words: [String]; var looped: Bool }

    /// Understands quotes, comments, loops, functions, `$( )` and here-documents. Good enough to tell programs from text.
    static func split(_ command: String) -> (parts: [Part], functions: Set<String>, documents: [(part: Int, text: String)]) {
        let c = Array(command.utf8)
        var parts: [Part] = [], functions = Set<String>(), words: [String] = [], word: [UInt8] = [], started = false, quote: UInt8 = 0
        var outer: [(words: [String], word: [UInt8], quote: UInt8, tick: Bool)] = [], expected: [(name: String, part: Int)] = [], documents: [(part: Int, text: String)] = [], loops = 0, i = 0
        func at(_ n: Int) -> UInt8 { n >= 0 && n < c.count ? c[n] : 0 }
        func endWord() {
            if started || !word.isEmpty { words.append(String(decoding: word, as: UTF8.self)) }
            word = []; started = false
        }
        func endPart() {
            endWord()
            strip: while let k = words.first {
                switch k {
                case "while", "until": loops += 1; words.removeFirst()
                case "for", "select": loops += 1; words = []
                case "done": loops = max(0, loops - 1); words = []
                case "case", "esac", "fi", "}", "in": words = []
                case "function": if words.count > 1 { functions.insert(words[1]) }; words = []
                case "do", "if", "then", "elif", "else", "!", "{", "time", "exec", "command", "nohup", "builtin": words.removeFirst()
                default: break strip
                }
            }
            if !words.isEmpty { parts.append(Part(words: words, looped: loops > 0)) }
            words = []
        }
        func enter(tick: Bool = false) { outer.append((words, word, quote, tick)); words = []; word = []; started = false; quote = 0 }
        func leave() {
            endPart()
            guard let o = outer.popLast() else { return }
            // What it prints isn't known, so it stays marked as a variable.
            words = o.words; word = o.word + [UInt8(ascii: "$")]; quote = o.quote; started = true
        }
        while i < c.count {
            let ch = c[i]
            if quote == UInt8(ascii: "'") {
                if ch == quote { quote = 0 } else { word.append(ch) }
            } else if ch == UInt8(ascii: "\\") {
                if at(i + 1) != 10 { word.append(at(i + 1)) }
                i += 1
            } else if ch == UInt8(ascii: "$"), at(i + 1) == UInt8(ascii: "(") {
                if at(i + 2) == UInt8(ascii: "(") {
                    while i < c.count, !(c[i] == UInt8(ascii: ")") && at(i + 1) == UInt8(ascii: ")")) { i += 1 }
                    word.append(UInt8(ascii: "0"))
                } else { enter() }
                i += 1
            } else if ch == UInt8(ascii: "`") {
                if outer.last?.tick == true { leave() } else { enter(tick: true) }
            } else if quote != 0 {
                if ch == quote { quote = 0 } else { word.append(ch) }
            } else {
                switch ch {
                case UInt8(ascii: "'"), UInt8(ascii: "\""): quote = ch; started = true
                case UInt8(ascii: "#") where word.isEmpty && !started:
                    while i + 1 < c.count, c[i + 1] != 10 { i += 1 }
                case 10:
                    endPart()
                    for document in expected {
                        let begin = i + 1
                        var end = begin
                        while i < c.count {
                            let from = i + 1
                            i = from
                            while i < c.count, c[i] != 10 { i += 1 }
                            guard from < c.count else { break }
                            if String(decoding: c[from..<i], as: UTF8.self).trimmingCharacters(in: .whitespaces) == document.name { break }
                            end = min(i, c.count)
                        }
                        if end > begin { documents.append((document.part, String(decoding: c[begin..<end], as: UTF8.self))) }
                    }
                    expected = []
                case UInt8(ascii: ";"), UInt8(ascii: "|"): endPart()
                case UInt8(ascii: "&"):
                    if at(i - 1) == UInt8(ascii: ">") || at(i + 1) == UInt8(ascii: ">") { word.append(ch) } else { endPart() }
                case UInt8(ascii: "("):
                    if at(i + 1) == UInt8(ascii: ")"), !word.isEmpty {
                        functions.insert(String(decoding: word, as: UTF8.self))
                        word = []; words = []; i += 1
                    } else if word.last == UInt8(ascii: "=") {
                        while i < c.count, c[i] != UInt8(ascii: ")") { i += 1 }
                    } else {
                        // In <( ) and >( ), the sign belongs to what's inside.
                        if word == [UInt8(ascii: "<")] || word == [UInt8(ascii: ">")] { word = [] }
                        enter()
                    }
                case UInt8(ascii: ")"):
                    // Without an opening one, this ends a pattern in a case statement.
                    if outer.isEmpty { word = []; words = []; started = false } else {
                        let subshell = outer.last.map { $0.words.isEmpty && $0.word.isEmpty } ?? false
                        leave()
                        if subshell { word = []; started = false }
                    }
                case UInt8(ascii: "<") where at(i + 1) == UInt8(ascii: "<") && at(i + 2) != UInt8(ascii: "<"):
                    endWord()
                    i += 2
                    if at(i) == UInt8(ascii: "-") { i += 1 }
                    while at(i) == 32 { i += 1 }
                    var name: [UInt8] = []
                    while i < c.count, !" \t\n;|&)<>".utf8.contains(c[i]) { if !"'\"\\".utf8.contains(c[i]) { name.append(c[i]) }; i += 1 }
                    if !name.isEmpty { expected.append((String(decoding: name, as: UTF8.self), parts.count)) }
                    continue
                case 32, 9, 13: endWord()
                default: word.append(ch)
                }
            }
            i += 1
        }
        while !outer.isEmpty { leave() }
        endPart()
        return (parts, functions, documents)
    }

    static func seconds(_ word: String?) -> Double {
        guard let word, let last = word.last else { return 0 }
        let unit: Double = switch last { case "m": 60; case "h": 3600; default: 1 }
        // A variable, such as $DELAY. Most are a few seconds.
        return Double(last.isLetter ? String(word.dropLast()) : word).map { $0 * unit } ?? 5
    }

    static func isTemporary(_ path: String) -> Bool {
        path.contains("$") || path.contains("/tmp/") || path.hasPrefix("/tmp") || path.contains("/scratch") || path.hasPrefix("/var/folders") || path.hasPrefix("/private/")
    }

    static func opensBrowser(_ text: String) -> Bool {
        ["playwright", "puppeteer", "chromium", "page.goto"].contains { text.contains($0) }
    }

    static func fileName(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    // MARK: Naming a program

    /// Takes off what only wraps a command: variables, redirects, `timeout 60` and `agentshift run --`.
    static func unwrap(_ words: [String]) -> [String] {
        var out: [String] = [], skip = false
        for w in words {
            if skip { skip = false; continue }
            let sign = w.drop { $0.isNumber || $0 == "&" }
            if let s = sign.first, s == ">" || s == "<" { skip = sign.allSatisfy { ">|<".contains($0) }; continue }
            out.append(w)
        }
        while let first = out.first {
            let program = first.split(separator: "/").last.map(String.init) ?? first
            if let equals = first.firstIndex(of: "="), equals != first.startIndex, first[..<equals].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { out.removeFirst(); continue }
            switch program {
            case "agentshift" where out.count > 1 && out[1] == "run": out.removeFirst(out.count > 2 && out[2] == "--" ? 3 : 2)
            case "timeout", "gtimeout": out.removeFirst(); dropOptions(&out); if !out.isEmpty { out.removeFirst() }
            case "env", "sudo", "nice", "caffeinate", "time", "arch", "npx", "bunx", "pnpx", "uvx": out.removeFirst(); dropOptions(&out)
            default: return out
            }
        }
        return out
    }

    private static func dropOptions(_ words: inout [String]) {
        while let w = words.first, w.hasPrefix("-") { words.removeFirst(["-p", "-n", "-s", "-k", "--package"].contains(w) && words.count > 1 ? 2 : 1) }
    }

    static let managers: Set<String> = ["pnpm", "npm", "yarn", "bun"]
    static let interpreters: Set<String> = ["node", "tsx", "ts-node", "python", "python3", "bun", "deno", "ruby", "perl", "php", "bash", "sh", "zsh", "osascript"]
    static let withCommands: Set<String> = [
        "gh", "docker", "cargo", "go", "swift", "vercel", "railway", "supabase", "next", "vite", "astro", "turbo", "nx", "expo", "docusaurus",
        "playwright", "cypress", "xcrun", "brew", "pod", "make", "just", "gradlew", "gradle", "mvn", "dotnet", "mix", "rails", "bundle", "uv", "poetry", "prisma", "wrangler", "terraform",
    ]
    static let small = Set("""
        cd echo printf cat ls head tail grep egrep fgrep rg sed awk cut wc sort uniq tr test [ [[ ]] true false : export set source . mkdir rmdir rm cp mv touch pwd which type \
        kill pkill killall pgrep ps lsof date read unset return exit local basename dirname tee diff cmp file stat chmod ln xargs jq env trap wait uptime find du df declare typeset \
        break continue shift eval column comm seq paste nl rev md5 shasum sips open shopt setopt ulimit alias let mktemp realpath readlink hostname whoami id uname sw_vers sysctl clear less more yes disown jobs fg bg umask pushd popd bc expr fd bat tree strings xxd od base64 plutil defaults
        """.split(separator: " ").map(String.init))

    /// Nil for tools that take almost no time.
    static func name(_ words: [String], temporary: Bool = false) -> String? {
        guard let first = words.first, let program = first.split(separator: "/").last.map(String.init) else { return nil }
        let rest = Array(words.dropFirst())
        if managers.contains(program), !(program == "bun" && rest.first.map { $0.contains(".") } == true) {
            var plain: [String] = [], skip = false
            for w in rest {
                if skip { skip = false } else if ["--filter", "-F", "-C", "--dir", "--prefix", "-w", "--workspace", "--cwd"].contains(w) { skip = true } else if !w.hasPrefix("-") { plain.append(w) }
            }
            guard let command = plain.first else { return "\(program) install" }
            if ["exec", "dlx", "x"].contains(command) { return name(unwrap(Array(plain.dropFirst())), temporary: temporary) }
            if ["i", "ci", "add", "install"].contains(command) { return "\(program) install" }
            return "\(program) \(command == "run" ? plain.dropFirst().first ?? "run" : command)"
        }
        if interpreters.contains(program) {
            if program == "node", rest.contains("--test") { return "node --test" }
            var i = 0
            while i < rest.count {
                let w = rest[i]
                if w == "-m", i + 1 < rest.count { return rest[i + 1] }
                if ["-e", "-c", "-p", "-", "--eval", "--print", "-pe", "-ne"].contains(w) { break }
                if ["--import", "-r", "--require", "--loader", "--env-file", "--tsconfig", "-C"].contains(w) { i += 2; continue }
                if w.hasPrefix("-") { i += 1; continue }
                if ["test", "run"].contains(w), ["bun", "deno"].contains(program) { return "\(program) \(w)" }
                return script(w, by: program, temporary: temporary)
            }
            return program + typed
        }
        if program == "git" {
            return rest.first { ["push", "pull", "fetch", "clone", "commit"].contains($0) }.map { "git " + $0 }
        }
        if small.contains(program) || program.hasPrefix("-") { return nil }
        if withCommands.contains(program) {
            let command = rest.first { !$0.hasPrefix("-") } ?? ""
            return command.allSatisfy { $0.isLetter || $0.isNumber || "-_:".contains($0) } && !command.isEmpty ? "\(program) \(command)" : program
        }
        // A program in a folder for programs goes by its own name. Anything else with a path is a script.
        if first.contains("/"), !first.contains("bin/"), !first.hasPrefix("/Applications") { return script(first, by: "shell", temporary: temporary) }
        return program.allSatisfy { $0.isLetter || $0.isNumber || "._+:-".contains($0) } && program.contains(where: \.isLetter) ? program : nil
    }

    /// Scripts in a project go by the end of their path.
    static func script(_ path: String, by program: String, temporary: Bool) -> String {
        if isTemporary(path) || temporary && !path.hasPrefix("/") {
            let name = fileName(path)
            return name.contains("$") ? program + typed : saved + name
        }
        return path.split(separator: "/").filter { $0 != "." && $0 != ".." }.suffix(2).joined(separator: "/")
    }
}

/// What agents waited for, in groups anyone can recognize.
public enum WaitKind: String, Codable, Sendable, CaseIterable {
    case browser, tests, checks, builds, installs, scripts, oneOffs, sleeping, services, databases, git, programs, small, web, tools, summaries

    public var title: String {
        switch self {
        case .browser: "Checking pages in a browser"
        case .tests: "Tests"
        case .checks: "Typechecks and lint"
        case .builds: "Builds"
        case .installs: "Installing packages"
        case .scripts: "Scripts in your projects"
        case .oneOffs: "Scripts they wrote on the spot"
        case .sleeping: "Fixed waits"
        case .services: "Online services"
        case .databases: "Databases"
        case .git: "Git"
        case .programs: "Other programs"
        case .small: "Small commands"
        case .web: "Web pages and searches"
        case .tools: "Other tools"
        case .summaries: "Summarizing long threads"
        }
    }

    /// Work that wants most of the processor.
    var isHeavy: Bool { [.tests, .checks, .builds].contains(self) }

    init(step: String) {
        if step == Steps.browser { self = .browser; return }
        if step.hasSuffix(Steps.typed) || step.hasPrefix(Steps.saved) { self = .oneOffs; return }
        let step = Steps.fileName(step.lowercased()), words = step.split(separator: " ").map(String.init), program = words.first ?? "", command = words.dropFirst().first ?? ""
        let services: Set<String> = ["curl", "wget", "gh", "ssh", "scp", "rsync", "vercel", "railway", "supabase", "wrangler", "aws", "gcloud", "terraform", "fly", "flyctl", "netlify", "heroku", "ping", "dig"]
        let databases: Set<String> = ["psql", "pg_dump", "pg_restore", "createdb", "dropdb", "initdb", "pg_ctl", "sqlite3", "mysql", "redis-cli", "mongosh", "prisma"]
        let checks: Set<String> = ["tsc", "tsgo", "vue-tsc", "eslint", "oxlint", "prettier", "biome", "ruff", "mypy", "pyright", "black", "swiftlint", "swiftformat", "stylelint", "knip", "rubocop", "rustfmt"]
        let tests: Set<String> = ["vitest", "jest", "pytest", "rspec", "mocha", "ava", "tox", "phpunit"]
        let builds: Set<String> = ["xcodebuild", "esbuild", "webpack", "rollup", "tsup", "swiftc", "clang", "gcc", "cmake", "ninja"]
        func says(_ list: String...) -> Bool { list.contains { step.contains($0) } }
        if program == "git" { self = .git }
        else if command == "install" || ["pip", "pip3", "pod", "brew"].contains(program) || step == "bundle install" || step == "uv sync" { self = .installs }
        else if services.contains(program) { self = .services }
        else if databases.contains(program) { self = .databases }
        else if checks.contains(program) || says("typecheck", "type-check", "check-types", "lint") || ["check", "clippy", "fmt", "format", "vet"].contains(command) { self = .checks }
        else if says("e2e", "playwright", "cypress") { self = .browser }
        else if tests.contains(program) || says("test", ".spec.") { self = .tests }
        else if builds.contains(program) || says("build") || ["bundle", "export", "assemble"].contains(command) || ["make", "gradlew", "gradle", "mvn"].contains(program) { self = .builds }
        else if Steps.managers.contains(program) || [".ts", ".js", ".mjs", ".cjs", ".tsx", ".py", ".sh", ".rb", ".php"].contains(where: program.hasSuffix) { self = .scripts }
        else { self = .programs }
    }
}
