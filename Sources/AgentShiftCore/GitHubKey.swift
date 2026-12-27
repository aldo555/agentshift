import Foundation

/// Gives this Mac its own GitHub key, so commits and pushes don't wait for someone to unlock 1Password after a restart.
/// Nothing is copied out of 1Password, and deleting the key on GitHub affects no other computer.
public struct GitHubKey: Sendable {
    public enum Step: Sendable, Equatable {
        case working(String)
        /// Someone has to enter this code on GitHub. Any device will do.
        case approve(code: String, page: URL)
    }

    /// What goes through 1Password now.
    struct Use: Equatable {
        var signing: Bool
        /// Such as github.com. Only the ones this Mac's projects use.
        var hosts: [String]
        var isNeeded: Bool { signing || !hosts.isEmpty }
        var forGitHub: Bool { signing || hosts.contains(GitHubKey.host) }
    }

    struct Tools: Sendable {
        var gh: String?
        var ssh = "/usr/bin/ssh"
        static let git = "/usr/bin/git", keygen = "/usr/bin/ssh-keygen"
    }

    static let host = "github.com", id = "1password", name = "agentshift-github"
    static let scopes = ["admin:public_key", "admin:ssh_signing_key"]
    static let first = "# Added by AgentShift: this Mac’s own key for GitHub, so it doesn’t need 1Password.", last = "# End of what AgentShift added."

    let paths: Paths
    let tools: Tools
    var key: String { paths.home.path + "/.ssh/" + Self.name }
    var config: String { Files.real(paths.home.path + "/.ssh/config") }

    init(paths: Paths, tools: Tools) { self.paths = paths; self.tools = tools }
    public init(paths: Paths) { self.init(paths: paths, tools: Tools(gh: Shell.find("gh", home: paths.home))) }

    // MARK: Is 1Password needed?

    func use(by projects: [T3Project]) -> Use {
        let signing = git(["config", "--global", "--includes", "--get", "gpg.ssh.program"]).lowercased().contains("1password")
        guard let text = try? String(contentsOfFile: config, encoding: .utf8), text.range(of: "1password", options: .caseInsensitive) != nil || text.range(of: "include", options: .caseInsensitive) != nil
        else { return Use(signing: signing, hosts: []) }
        var hosts = Set(projects.compactMap { Self.sshHost(git(["-C", $0.root, "remote", "get-url", "--push", "origin"])) })
        if projects.isEmpty { hosts = [Self.host] }
        return Use(signing: signing, hosts: hosts.filter { agent(for: $0).lowercased().contains("1password") }.sorted())
    }

    /// Asks ssh itself, because the first matching line of its settings wins.
    private func agent(for host: String) -> String {
        Shell.run(tools.ssh, ["-F", config, "-G", host]).output.split(separator: "\n").first { $0.hasPrefix("identityagent ") }.map { String($0.dropFirst(14)) } ?? ""
    }

    /// `git@github.com:me/app.git` → `github.com`. Nothing for https, which doesn't use a key.
    static func sshHost(_ address: String) -> String? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("ssh://") { return URL(string: address)?.host() }
        guard !address.contains("://"), let colon = address.firstIndex(of: ":") else { return nil }
        return address[..<colon].split(separator: "@").last.map(String.init)
    }

    // MARK: Setting it up

    /// Everything is tried out before anything changes, and put back if commits don't work afterwards.
    /// Returns what the person should still know. Blocks while it waits for them.
    public func setUp(projects: [T3Project], progress: (Step) -> Void) throws -> [String] {
        guard let gh = tools.gh else { throw AgentShiftError("AgentShift needs GitHub’s own tool for this. Install it first, with the fix on the Setup page.") }
        let use = use(by: projects)
        guard use.forGitHub else { throw AgentShiftError("Commits don’t go through 1Password on this Mac, so there’s nothing to change.") }
        progress(.working("Making a key"))
        let publicKey = try makeKey()
        let account = login(gh)
        if account.map({ isRegistered(publicKey, gh, account: $0) }) != true { try register(publicKey, gh, account: account, progress) }
        progress(.working("Trying it out"))
        try checkSignIn()
        let refused = refusals(projects)
        let old = SetupUndo.GitKey(signingKey: setting("user.signingkey"), program: setting("gpg.ssh.program"), format: setting("gpg.format"), signing: use.signing)
        do {
            try switchOver(signing: use.signing)
            if use.signing { try checkCommit() }
            guard !self.use(by: projects).forGitHub else { throw AgentShiftError("Another setting on this Mac still sends commits to 1Password.") }
        } catch {
            try? restore(old)
            throw error
        }
        try Setup(paths: paths).remember(SetupUndo(id: Self.id, title: "This Mac uses its own GitHub key", date: Date(), commands: [], gitKey: old))
        ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Gave this Mac its own GitHub key", detail: "Commits no longer need 1Password."))
        return refused.isEmpty ? [] : ["GitHub didn’t let the new key into \(refused.formatted(.list(type: .and))). On github.com, open Settings, then SSH and GPG keys, and choose Configure SSO next to \(title)."]
    }

    /// How GitHub lists the key, so it's clear later which Mac it belongs to.
    var title: String {
        let name = T3Code(paths: paths).macName()
        return "\(name == "This Mac" ? Host.current().localizedName ?? "Mac" : name) (AgentShift)"
    }

    /// Uses the one from an earlier try when there is one, so GitHub doesn't end up with a list of them.
    private func makeKey() throws -> String {
        let folder = (key as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: key) {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let r = Shell.run(Tools.keygen, ["-q", "-t", "ed25519", "-N", "", "-C", title, "-f", key])
            guard r.ok else { throw AgentShiftError("This Mac couldn’t make a key. \(r.error)") }
        }
        guard let text = try? String(contentsOfFile: key + ".pub", encoding: .utf8) else { throw AgentShiftError("\(paths.display(key)).pub is missing. Delete \(paths.display(key)) and try again.") }
        return Self.body(text)
    }

    /// The kind and the key, without the name at the end.
    static func body(_ key: String) -> String { key.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ") }

    // MARK: GitHub

    private func login(_ gh: String, _ env: [String: String]? = nil) -> String? {
        let r = Shell.run(gh, ["api", "user", "-q", ".login"], environment: env)
        let name = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && !name.isEmpty ? name : nil
    }

    /// Anyone can read these two lists, so it takes no extra access.
    private func isRegistered(_ key: String, _ gh: String, account: String) -> Bool {
        ["keys", "ssh_signing_keys"].allSatisfy { list in
            Shell.run(gh, ["api", "users/\(account)/\(list)?per_page=100", "-q", ".[].key"]).output.split(separator: "\n").contains { Self.body(String($0)) == key }
        }
    }

    /// Adding a key needs more access than agents should have. So this signs in separately, once, and forgets it again.
    private func register(_ key: String, _ gh: String, account: String?, _ progress: (Step) -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "agentshift-github-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        var env = ProcessInfo.processInfo.environment
        for name in ["GH_TOKEN", "GITHUB_TOKEN", "GH_HOST"] { env[name] = nil }
        env["GH_CONFIG_DIR"] = folder.path
        // Signing in can also change Git's settings, or open a browser on a Mac nobody is looking at.
        env["GIT_CONFIG_GLOBAL"] = folder.path + "/gitconfig"
        env["GH_BROWSER"] = "/usr/bin/true"
        progress(.working("Asking GitHub for a code"))
        try signIn(gh, env, progress)
        progress(.working("Adding the key to GitHub"))
        guard let who = login(gh, env) else { throw AgentShiftError("GitHub signed in, but didn’t say as who. Try again.") }
        if let account, who.lowercased() != account.lowercased() {
            throw AgentShiftError("You approved it as \(who), but this Mac uses \(account) on GitHub. Sign in to GitHub as \(account) and try again.")
        }
        for type in ["authentication", "signing"] {
            let r = Shell.run(gh, ["ssh-key", "add", self.key + ".pub", "--title", title, "--type", type], environment: env)
            guard r.ok else { throw AgentShiftError("GitHub didn’t accept the key. \(r.error.trimmingCharacters(in: .whitespacesAndNewlines))") }
        }
    }

    private func signIn(_ gh: String, _ env: [String: String], _ progress: (Step) -> Void) throws {
        let process = Process(), pipe = Pipe(), lock = NSLock()
        nonisolated(unsafe) var said = ""
        process.executableURL = URL(filePath: gh)
        process.arguments = ["auth", "login", "--hostname", Self.host, "--git-protocol", "https", "--web", "--skip-ssh-key", "--insecure-storage", "--scopes", Self.scopes.joined(separator: ",")]
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { lock.withLock { said += String(decoding: data, as: UTF8.self) } }
        }
        try process.run()
        // GitHub's codes work for 15 minutes.
        let end = Date().addingTimeInterval(16 * 60)
        var shown = false
        while process.isRunning {
            if Task.isCancelled || Date() > end { process.terminate(); process.waitUntilExit(); break }
            if !shown, let (code, page) = Self.code(in: lock.withLock { said }) { shown = true; progress(.approve(code: code, page: page)) }
            usleep(200_000)
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if Task.isCancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            throw AgentShiftError(shown ? "Nobody approved the code on GitHub in time. Nothing was changed." : "GitHub didn’t give a code. Check this Mac’s internet connection and try again.")
        }
    }

    static func code(in text: String) -> (String, URL)? {
        guard let code = text.range(of: #"\b[A-Z0-9]{4}-[A-Z0-9]{4}\b"#, options: .regularExpression),
              let page = text.range(of: #"https://github\.com/\S+"#, options: .regularExpression), let url = URL(string: String(text[page])) else { return nil }
        return (String(text[code]), url)
    }

    // MARK: Trying it out

    /// Only this key: no agent, and none of this Mac's other settings.
    private var alone: [String] { ["-F", "/dev/null", "-i", key, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10"] }

    private func checkSignIn() throws {
        var said = ""
        // A new key can take GitHub a few seconds.
        for wait in [0, 1, 2, 4] {
            sleep(UInt32(wait))
            said = Shell.run(tools.ssh, alone + ["-T", "git@\(Self.host)"], timeout: 15).error
            if said.contains("successfully authenticated") { return }
        }
        throw AgentShiftError("GitHub has the new key but doesn’t accept it yet, so nothing was changed. Try again in a minute. \(said.split(separator: "\n").last ?? "")")
    }

    /// Companies can ask for an extra approval per key. One project of each owner is enough to find out.
    private func refusals(_ projects: [T3Project]) -> [String] {
        var tried = Set<String>(), refused: [String] = []
        let command = ([tools.ssh] + alone).map(Setup.quote).joined(separator: " ")
        for project in projects {
            let address = git(["-C", project.root, "remote", "get-url", "--push", "origin"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.sshHost(address) == Self.host, let owner = Self.owner(address), tried.insert(owner).inserted else { continue }
            var env = environment
            env["GIT_SSH_COMMAND"] = command
            if !Shell.run(Tools.git, ["ls-remote", "-q", address, "HEAD"], environment: env, timeout: 20).ok { refused.append(owner) }
        }
        return refused
    }

    static func owner(_ address: String) -> String? {
        let path = address.hasPrefix("ssh://") ? URL(string: address)?.path() ?? "" : address.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        return path.split(separator: "/").first.map(String.init)
    }

    /// Makes a real signed commit in a throwaway folder, with no agent to fall back on.
    private func checkCommit() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "agentshift-commit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let signers = folder.path + "/signers"
        try "test@example.com \(Self.body(String(contentsOfFile: key + ".pub", encoding: .utf8)))\n".write(toFile: signers, atomically: true, encoding: .utf8)
        var env = environment
        env["SSH_AUTH_SOCK"] = nil
        let base = ["-C", folder.path, "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "core.hooksPath=/dev/null", "-c", "gpg.ssh.allowedSignersFile=\(signers)"]
        for step in [["init", "-q"], ["commit", "-q", "--allow-empty", "--no-verify", "-S", "-m", "Test"], ["verify-commit", "HEAD"]] {
            let r = Shell.run(Tools.git, base + step, environment: env)
            guard r.ok else { throw AgentShiftError("A test commit didn’t work with the new key, so AgentShift put everything back. \(r.error.trimmingCharacters(in: .whitespacesAndNewlines))") }
        }
    }

    // MARK: Changing settings

    private var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = paths.home.path
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }
    private func git(_ arguments: [String]) -> String { Shell.run(Tools.git, arguments, environment: environment).output }
    private func setting(_ name: String) -> String? {
        let r = Shell.run(Tools.git, ["config", "--global", "--get", name], environment: environment)
        return r.ok ? r.output.trimmingCharacters(in: .newlines) : nil
    }
    private func set(_ name: String, _ value: String?) throws {
        if value == nil, setting(name) == nil { return }
        let r = Shell.run(Tools.git, ["config", "--global"] + (value.map { [name, $0] } ?? ["--unset", name]), environment: environment)
        guard r.ok else { throw AgentShiftError("Git’s settings couldn’t be changed. \(r.error.trimmingCharacters(in: .whitespacesAndNewlines))") }
    }

    private func switchOver(signing: Bool) throws {
        if signing {
            try set("gpg.format", "ssh")
            try set("user.signingkey", key)
            // Written out, because the setting for 1Password can also come from a file this one includes.
            try set("gpg.ssh.program", Tools.keygen)
        }
        try writeConfig(Self.adding(to: readConfig(), key: key))
    }

    /// Leaves anything that someone changed since then.
    func restore(_ old: SetupUndo.GitKey) throws {
        if old.signing {
            if setting("user.signingkey") == key { try set("user.signingkey", old.signingKey) }
            if setting("gpg.ssh.program") == Tools.keygen { try set("gpg.ssh.program", old.program) }
            if setting("gpg.format") == "ssh" { try set("gpg.format", old.format) }
        }
        try writeConfig(Self.removing(from: readConfig()))
    }

    /// For Put back. The key can't be used by anyone once it's gone from here, even while GitHub still lists it.
    func undo(_ old: SetupUndo.GitKey) throws {
        try restore(old)
        for file in [key, key + ".pub"] { try? FileManager.default.removeItem(atPath: file) }
    }

    private func readConfig() -> String { (try? String(contentsOfFile: config, encoding: .utf8)) ?? "" }
    private func writeConfig(_ text: String) throws {
        let manager = FileManager.default, mode = (try? manager.attributesOfItem(atPath: config))?[.posixPermissions] ?? 0o600
        if text.isEmpty { if manager.fileExists(atPath: config) { try manager.removeItem(atPath: config) }; return }
        guard text != readConfig() else { return }
        try text.write(toFile: config, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: config)
    }

    /// At the top, because ssh takes the first setting it finds. "Host *" keeps the rest meaning what it did before.
    static func adding(to text: String, key: String) -> String {
        """
        \(first)
        Host \(host)
          IdentityFile "\(key)"
          IdentitiesOnly yes
          IdentityAgent none
        Host *
        \(last)

        """ + removing(from: text)
    }

    static func removing(from text: String) -> String {
        guard let start = text.range(of: first), let end = text.range(of: last + "\n", range: start.upperBound..<text.endIndex) else { return text }
        return String(text[..<start.lowerBound] + text[end.upperBound...])
    }
}
