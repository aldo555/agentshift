import Foundation
import Testing
@testable import AgentShiftCore

/// Real git, ssh settings and signatures in a throwaway home. Only GitHub itself is played by two small scripts.
struct GitHubKeyTests: Sendable {
    let paths: Paths, home: String, github: String, maker: GitHubKey
    static let sshBefore = "AddKeysToAgent no\nHost *\n\tIdentityAgent \"~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock\"\n"
    static let gitBefore = """
    [gpg]
    \tformat = ssh
    [user]
    \tname = Me
    \temail = me@example.com
    \tsigningkey = ssh-rsa AAAAold
    [gpg "ssh"]
    \tprogram = /Applications/1Password.app/Contents/MacOS/op-ssh-sign
    [commit]
    \tgpgsign = true

    """

    init() throws {
        paths = try temporaryPaths()
        home = paths.home.path
        github = home + "/github"
        try write(Self.sshBefore, home + "/.ssh/config")
        try write(Self.gitBefore, home + "/.gitconfig")
        for list in ["authentication", "signing"] { try write("ssh-ed25519 AAAAother\n", github + "/" + list) }
        try write("me", github + "/approver")
        // Knows two accounts: the one agents use every day, which can't add keys, and the one that gets approved with a code.
        try write("""
        #!/bin/sh
        g='\(github)'
        case "$1 $2" in
          "auth login")
            [ -n "$GH_CONFIG_DIR" ] && [ -n "$GIT_CONFIG_GLOBAL" ] || exit 9
            echo x >> "$g/codes"; echo "$GH_CONFIG_DIR" > "$g/folder"
            printf '\\n! First copy your one-time code: 7A1B-2C3D\\nOpen this URL to continue in your web browser: https://github.com/login/device\\n' >&2
            [ -f "$g/never" ] && exec sleep 60
            sleep 0.5; [ -f "$g/denied" ] && exit 1
            echo token > "$GH_CONFIG_DIR/hosts.yml" ;;
          "api user") if [ -n "$GH_CONFIG_DIR" ]; then cat "$GH_CONFIG_DIR/hosts.yml" >/dev/null && cat "$g/approver"; else echo me; fi ;;
          "api users/me/keys?per_page=100") cat "$g/authentication" ;;
          "api users/me/ssh_signing_keys?per_page=100") cat "$g/signing" ;;
          "ssh-key add") [ -f "$GH_CONFIG_DIR/hosts.yml" ] || exit 4; cat "$3" >> "$g/$7"; echo "$5" >> "$g/titles" ;;
          *) echo "unexpected: $*" >&2; exit 8 ;;
        esac
        """, home + "/bin/gh")
        try write("""
        #!/bin/sh
        g='\(github)'
        for a in "$@"; do last="$a"; [ "$a" = -G ] && exec /usr/bin/ssh "$@"; done
        [ -f "$g/down" ] && { echo "Permission denied (publickey)." >&2; exit 255; }
        case "$last" in
          git@github.com) echo "Hi me! You’ve successfully authenticated, but GitHub does not provide shell access." >&2; exit 1 ;;
          *upload-pack*corp/*) echo "ERROR: The organization has enabled SAML SSO." >&2; exit 128 ;;
          *upload-pack*) exec /usr/bin/git upload-pack "$g/repo" ;;
        esac
        exit 255
        """, home + "/bin/ssh")
        for tool in ["gh", "ssh"] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/bin/" + tool) }
        #expect(Shell.run("/usr/bin/git", ["init", "-q", "--bare", github + "/repo"]).ok)
        maker = GitHubKey(paths: paths, tools: .init(gh: home + "/bin/gh", ssh: home + "/bin/ssh"))
    }

    func project(_ name: String, _ address: String) throws -> T3Project {
        let root = home + "/Projects/" + name
        #expect(Shell.run("/usr/bin/git", ["init", "-q", root]).ok && Shell.run("/usr/bin/git", ["-C", root, "remote", "add", "origin", address]).ok)
        return T3Project(id: name, title: name, root: root, lastActivity: nil)
    }
    func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path.hasPrefix("/") ? path : home + "/" + path) }
    var codes: Int { read("github/codes").count / 2 }
    var signInFolder: String { read("github/folder").trimmingCharacters(in: .newlines) }
    func git(_ arguments: [String]) -> ShellResult {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home; env["SSH_AUTH_SOCK"] = nil
        return Shell.run("/usr/bin/git", arguments, environment: env)
    }
    func agent(_ host: String) -> String { Shell.run("/usr/bin/ssh", ["-F", home + "/.ssh/config", "-G", host]).output.split(separator: "\n").first { $0.hasPrefix("identityagent") }.map(String.init) ?? "" }
    func unchanged() -> Bool { read(".ssh/config") == Self.sshBefore && git(["config", "--global", "gpg.ssh.program"]).output.contains("op-ssh-sign") && git(["config", "--global", "user.signingkey"]).output == "ssh-rsa AAAAold\n" }
    func failure(_ projects: [T3Project]) -> String { do { _ = try maker.setUp(projects: projects) { _ in }; return "" } catch { return error.localizedDescription } }

    @Test func commitsWorkWithoutOnePasswordAndCanGoBack() throws {
        let app = try project("app", "git@github.com:me/app.git")
        let projects = [app, try project("site", "git@github.com:corp/site.git"), try project("web", "https://github.com/me/web.git")]
        #expect(!git(["-C", app.root, "commit", "-q", "--allow-empty", "-m", "x"]).ok, "the old way must need 1Password, or this proves nothing")
        var steps: [GitHubKey.Step] = []
        let notes = try maker.setUp(projects: projects) { steps.append($0) }
        #expect(steps.contains(.approve(code: "7A1B-2C3D", page: URL(string: "https://github.com/login/device")!)))
        #expect(notes.count == 1 && notes[0].contains("into corp.") && !notes[0].contains("me"), "\(notes)")

        // A normal commit is signed with the new key, with no agent running.
        #expect(git(["-C", app.root, "commit", "-q", "--allow-empty", "-m", "x"]).ok)
        #expect(git(["-C", app.root, "cat-file", "commit", "HEAD"]).output.contains("BEGIN SSH SIGNATURE"))
        #expect(agent("github.com") == "identityagent none" && agent("example.com").contains("1password"))
        #expect(read(".ssh/config").hasSuffix(Self.sshBefore))
        #expect(!maker.use(by: projects).isNeeded)
        let mode = try FileManager.default.attributesOfItem(atPath: maker.key)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // GitHub has it for both, next to the keys that were there. The sign-in that could add keys is gone.
        for list in ["authentication", "signing"] { #expect(read("github/" + list).split(separator: "\n").count == 2 && read("github/" + list).contains("AAAAother")) }
        #expect(!signInFolder.isEmpty && !exists(signInFolder))

        let setup = Setup(paths: paths), undo = setup.undoList()
        #expect(undo.map(\.id) == ["1password"] && undo[0].needsPassword == false)
        try setup.undo(undo)
        #expect(unchanged() && !exists(maker.key) && !exists(maker.key + ".pub") && setup.undoList().isEmpty)
        #expect(read(".gitconfig") == Self.gitBefore)
        #expect(maker.use(by: projects).forGitHub)
    }

    @Test func tryingAgainUsesTheSameKey() throws {
        let projects = [try project("app", "git@github.com:me/app.git")]
        try write("", github + "/down")
        #expect(failure(projects).contains("nothing was changed") && unchanged() && codes == 1)
        try FileManager.default.removeItem(atPath: github + "/down")
        #expect(try maker.setUp(projects: projects) { _ in }.isEmpty)
        #expect(codes == 1 && read("github/titles").split(separator: "\n").count == 2, "asked for another code")
    }

    @Test func wrongAccountOrNoApprovalChangesNothing() throws {
        let projects = [try project("app", "git@github.com:me/app.git")]
        try write("work", github + "/approver")
        #expect(failure(projects).contains("approved it as work, but this Mac uses me") && unchanged())
        #expect(read("github/titles").isEmpty && !exists(signInFolder))
        try write("", github + "/denied")
        #expect(failure(projects).contains("Nobody approved the code") && unchanged() && Setup(paths: paths).undoList().isEmpty)
    }

    @Test func cancelStopsTheWait() async throws {
        let projects = [try project("app", "git@github.com:me/app.git")], maker = maker
        try write("", github + "/never")
        let work = Task.detached(executorPreference: OwnThread()) { try maker.setUp(projects: projects) { _ in } }
        // Never forever: if setting up fails before it signs in, the test has to say so.
        for _ in 0..<600 where signInFolder.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!signInFolder.isEmpty)
        let start = Date()
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(Date().timeIntervalSince(start) < 3 && unchanged() && !exists(signInFolder))
    }

    @Test func putsEverythingBackWhenAnotherSettingWins() throws {
        // A file included at the end keeps sending signatures to 1Password.
        try write("[gpg \"ssh\"]\n\tprogram = /nowhere/1password/op-ssh-sign\n", home + "/work.gitconfig")
        let before = Self.gitBefore + "[include]\n\tpath = work.gitconfig\n"
        try write(before, home + "/.gitconfig")
        #expect(failure([try project("app", "git@github.com:me/app.git")]).contains("test commit didn’t work"))
        #expect(read(".gitconfig") == before && read(".ssh/config") == Self.sshBefore && Setup(paths: paths).undoList().isEmpty)
    }

    @Test func undoKeepsWhatSomeoneChangedSince() throws {
        _ = try maker.setUp(projects: [try project("app", "git@github.com:me/app.git")]) { _ in }
        #expect(git(["config", "--global", "user.signingkey", "/my/own.key"]).ok)
        try write(read(".ssh/config") + "Host pi\n  User pi\n", home + "/.ssh/config")
        try Setup(paths: paths).undo(Setup(paths: paths).undoList())
        #expect(git(["config", "--global", "user.signingkey"]).output == "/my/own.key\n")
        #expect(read(".ssh/config") == Self.sshBefore + "Host pi\n  User pi\n")
    }

    @Test func worksWithoutAnSSHSettingsFile() throws {
        try FileManager.default.removeItem(atPath: home + "/.ssh")
        _ = try maker.setUp(projects: []) { _ in }
        #expect(agent("github.com") == "identityagent none")
        try Setup(paths: paths).undo(Setup(paths: paths).undoList())
        #expect(!exists(".ssh/config"))
    }

    @Test func onlyAsksWhenOnePasswordIsReallyUsed() throws {
        let hub = try project("app", "git@github.com:me/app.git"), lab = try project("lab", "ssh://git@gitlab.com/me/lab.git"), web = try project("web", "https://github.com/me/web.git")
        #expect(maker.use(by: [hub, lab]) == .init(signing: true, hosts: ["github.com", "gitlab.com"]))
        try write("[user]\n\tname = Me\n", home + "/.gitconfig")
        #expect(maker.use(by: [web]).isNeeded == false && maker.use(by: [hub]).forGitHub)
        let other = maker.use(by: [lab])
        #expect(other.isNeeded && !other.forGitHub && Setup.onePassword(other).steps[0].contains("gitlab.com"))
        #expect(Setup.onePassword(maker.use(by: [hub])).fix == .ownKey)
        try write("Host pi\n  User pi\n", home + "/.ssh/config")
        #expect(!maker.use(by: [hub, lab]).isNeeded)
    }

    @Test(arguments: [("git@github.com:me/app.git", "github.com", "me"), ("ssh://git@github.com/me/app.git", "github.com", "me"), ("work:me/app", "work", "me")])
    func readsAddresses(_ address: String, _ host: String, _ owner: String) {
        #expect(GitHubKey.sshHost(address) == host && GitHubKey.owner(address) == owner)
        #expect(GitHubKey.sshHost("https://github.com/me/app.git") == nil && GitHubKey.sshHost("") == nil && GitHubKey.sshHost("/local/repo") == nil)
    }

    @Test func screenSharingIsNeverAProblemByItself() {
        let off = Setup(paths: paths).remoteScreen(false)
        #expect(!off.needsFixing && off.headline == "Screen Sharing is off" && !off.steps.isEmpty)
        #expect(!Remote.text([off]).contains("Only the user can do this"))
    }
}
