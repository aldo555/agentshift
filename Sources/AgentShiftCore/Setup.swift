import Foundation

public struct SetupCheck: Identifiable, Sendable, Hashable {
    public enum Status: String, Sendable, Codable { case good, attention, unknown }
    public enum Group: String, Sendable, CaseIterable {
        case unattended = "Runs without you"
        case reach = "Reachable from anywhere"
        case agents = "Ready for agents"
    }
    public enum Fix: Sendable, Hashable {
        /// Needs an administrator password. Each entry is one command, already split into arguments.
        case admin([[String]], undo: [[String]])
        case openAtLogin
        case keepT3CodeRunning
        case stopT3CodeNap
        /// Turns claude.ai connectors off in these project folders.
        case turnOffConnectors([String])
        /// Gives this Mac its own GitHub key. Someone approves it on GitHub, from any device.
        case ownKey
        /// Programs to install, without a password. Each entry is one command.
        case install([[String]])
        /// Something only a person can do, one step at a time, starting at `open`.
        case guide([String], open: Place?)
    }
    public enum Place: Sendable, Hashable {
        case settings(String), t3Code, app(String)
        static let sharing = Place.settings("x-apple.systempreferences:com.apple.Sharing-Settings.extension")
        static let users = Place.settings("x-apple.systempreferences:com.apple.Users-Groups-Settings.extension")
        static func privacy(_ part: String) -> Place { .settings("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?" + part) }
    }
    public var id: String
    public var group: Group
    public var title: String
    public var status: Status
    public var detail: String
    public var fix: Fix?
    /// Someone decided this one doesn't matter to them.
    public var ignored = false
    /// What's wrong, when it depends on what was found.
    public var problem: String?
    /// What the fix does, for anyone unsure about pressing the button.
    public var facts: [Fact] = []

    public init(_ id: String, _ group: Group, _ title: String, _ status: Status, _ detail: String, fix: Fix? = nil) {
        self.id = id; self.group = group; self.title = title; self.status = status; self.detail = detail
        self.fix = status == .good ? nil : fix
    }

    public var needsFixing: Bool { status == .attention && !ignored }

    /// Says what's wrong when something is, and what's right when it isn't.
    public var headline: String { status == .attention ? problem ?? Self.problems[id] ?? title : title }

    /// True when AgentShift can do it, with or without a password.
    public var isAutomatic: Bool { switch fix { case .guide, nil: false; default: true } }
    public var needsPassword: Bool { if case .admin = fix { true } else { false } }
    public var steps: [String] { if case .guide(let steps, _) = fix { steps } else { [] } }

    /// One line for the list you agree to when several are fixed at once.
    public var summary: String {
        switch fix {
        case .openAtLogin: "AgentShift and T3 Code open when you log in."
        case .keepT3CodeRunning: "T3 Code opens, and opens again if it quits."
        case .stopT3CodeNap: "macOS stops slowing T3 Code down."
        case .turnOffConnectors(let roots): "Connectors turn off in \(roots.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and))), and stay on everywhere else."
        case .ownKey: "This Mac gets its own GitHub key. You approve it with a code on GitHub."
        case .install(let commands): "Installs \(Setup.packages(commands))."
        case .admin: "\(title). macOS asks for your password."
        case .guide, nil: headline
        }
    }

    /// The first step already is to ask an agent, and an agent may be the one reading it.
    var agentCanHelp: Bool { steps.first?.hasPrefix("Ask an agent") ?? false }

    static let problems = [
        "sleep": "Falls asleep when nobody uses it",
        "autorestart": "Stays off after a power cut",
        "lowpower": "Low Power Mode slows it down",
        "login": "Waits for a password after a restart",
        "filevault": "A restart locks it until someone’s there",
        "startup": "T3 Code doesn’t open after a restart",
        "updates": "macOS can restart by surprise",
        "1password": "Commits stop working after a restart",
        "tunnel": "T3 Code may not work away from home",
        "git": "Git isn’t ready",
        "gh": "GitHub isn’t signed in",
        "providers": "No coding agent found",
        "connected": "Agents can’t use AgentShift yet",
        "t3": "Can’t read T3 Code",
        "nap": "macOS can slow T3 Code down",
        "t3awake": "T3 Code lets this Mac sleep",
        "t3storage": "T3 Code keeps its old files forever",
        "t3continue": "Agents stop for good after a restart",
        "tools": "Agents miss tools they often need",
        "disk": "Running out of space",
        "display": "The screens never turn off",
        "firstrun": "macOS slows down every new build",
        "synced": "Projects are in a synced folder",
        "connectors": "Agents load connectors they never use",
        "helpers": "Every agent starts heavy helper programs",
        "intel": "Some tools are made for Intel Macs",
    ]
}

extension SetupCheck {
    /// What happens when AgentShift fixes this one.
    var changes: [Fact] {
        guard status == .attention, let fix else { return [] }
        func facts(_ after: String, _ same: String, _ undo: String = Setup.putBack) -> [Fact] { [Fact("After this", after), Fact("Stays the same", same), Fact("To undo it", undo)] }
        switch fix {
        case .admin:
            switch id {
            case "sleep": return facts("This Mac stays on day and night while it’s plugged in, so you can always reach it. It uses a little more power.", "When the screens turn off, and what happens on battery.")
            case "autorestart": return facts("When the power comes back after a cut, this Mac starts by itself.", "Shut Down still turns it off until you press the power button.")
            case "display": return facts("The screens go dark after 10 minutes without use. The Mac and its agents keep working.", "Move the mouse or press a key and they’re back.")
            case "lowpower": return facts("This Mac runs at full speed while it’s plugged in. It can get warmer and louder.", "What happens on battery.")
            case "updates": return facts("macOS updates wait until you install them, in System Settings under General, then Software Update.", "Security fixes still install by themselves.")
            default: return []
            }
        case .openAtLogin:
            return facts("AgentShift opens when you log in, and opens T3 Code. If T3 Code quits, it opens again.", "Your other login items.", "Turn off “Open AgentShift at login” and “Keep T3 Code open” in AgentShift’s settings.")
        case .keepT3CodeRunning:
            return facts("AgentShift opens T3 Code, and opens it again whenever it quits.", "Everything in T3 Code.", "Turn off “Keep T3 Code open” in AgentShift’s settings.")
        case .stopT3CodeNap:
            return facts("macOS no longer slows T3 Code down while its window is hidden. It starts the next time T3 Code opens.", "Every other app.", "In Terminal, type defaults delete \(T3Code.bundleIDs[0]) NSAppSleepDisabled and press Return.")
        case .ownKey:
            return [Fact("After this", "Commits, pulls and pushes to GitHub work right after a restart, with nobody at the Mac. You approve the key once on GitHub, from any device, such as your phone."),
                    Fact("Stays the same", "1Password and the key in it, your other computers, and the Verified badge on earlier commits. Servers you reach through 1Password still use it."),
                    Fact("Worth knowing", "Programs on this Mac can use the key without 1Password asking you. It works only for GitHub, and you can delete it there at any time, under Settings, then SSH and GPG keys."),
                    Fact("To undo it", "\(Setup.putBack) Commits go through 1Password again, and the key is deleted from this Mac. GitHub keeps listing it until you delete it there, but nobody can use it.")]
        case .install(let commands):
            return facts("AgentShift runs \(commands.map { (($0[0] as NSString).lastPathComponent) + " " + $0.dropFirst().joined(separator: " ") }.formatted(.list(type: .and))). It can take a few minutes.", "Your projects and their packages.", "Ask an agent to remove them again.")
        case .turnOffConnectors, .guide: return []
        }
    }
}

/// A setting AgentShift changed, with the command that puts it back.
public struct SetupUndo: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var date: Date
    public var commands: [[String]]
    /// Projects where AgentShift turned connectors off. These need no password.
    public var folders: [String]?
    /// What Git used before this Mac got its own key.
    public var gitKey: GitKey?
    public struct GitKey: Codable, Sendable, Hashable {
        var signingKey: String?
        var program: String?
        var format: String?
        var signing: Bool
    }
    public var needsPassword: Bool { !commands.isEmpty }
}

/// Facts only the app can see, saved so the command line tool can report them too.
public struct AppState: Codable, Sendable, Equatable {
    public var opensAtLogin: Bool
    public init(opensAtLogin: Bool) { self.opensAtLogin = opensAtLogin }
    static let file = "app-state.json"
}

public struct Setup: Sendable {
    static let undoFile = "setup-undo.json"
    let paths: Paths
    let store: Store
    let sudo: String

    public init(paths: Paths, sudo: String = "/usr/bin/sudo") { self.paths = paths; store = Store(paths: paths); self.sudo = sudo }

    public func saveAppState(_ state: AppState) { try? store.save(state, to: AppState.file) }
    public func undoList() -> [SetupUndo] { ((try? store.load([SetupUndo].self, from: Self.undoFile)) ?? nil) ?? [] }

    public func checks(preferences: Preferences) async -> [SetupCheck] {
        let t3 = T3Code(paths: paths)
        async let power = Self.power()
        async let tools = toolChecks()
        async let screen = Self.portOpen(5900)
        async let ssh = Self.portOpen(22)
        let snap = t3.snapshot()
        let state = (try? store.load(AppState.self, from: AppState.file)) ?? nil
        let onePassword = GitHubKey(paths: paths).use(by: snap.projects)
        async let firstRun = firstRunCheck()
        async let connectors = connectorCheck(snap)
        var list = await powerChecks(power)
        list += [login(screen: await screen, ssh: await ssh), startup(state, preferences), updates()]
        list += [tunnel(snap, tailscale: NetworkAddress.hasTailscale(NetworkAddress.current())), remoteScreen(await screen)]
        if onePassword.isNeeded { list.append(Self.onePassword(onePassword)) }
        list += await tools
        list += t3Checks(snap, t3.settings())
        list += [await connectors, helpers(snap), intelTools(), await firstRun, synced(snap)].compactMap { $0 }
        list.append(disk(preferences))
        for i in list.indices {
            list[i].ignored = preferences.ignoredChecks.contains(list[i].id)
            if list[i].facts.isEmpty { list[i].facts = list[i].changes }
        }
        return list
    }

    // MARK: Runs without you

    static func power() async -> [String: String] { parsePower(Shell.run("/usr/bin/pmset", ["-g", "custom"]).output) }

    static func parsePower(_ text: String) -> [String: String] {
        var section = "", result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            if line.hasSuffix("Power:") { section = String(line); continue }
            guard section.hasPrefix("AC") else { continue }
            let words = line.split(separator: " ")
            if words.count >= 2 { result[words.dropLast().joined(separator: " ")] = String(words.last!) }
        }
        return result
    }

    func powerChecks(_ p: [String: String]) -> [SetupCheck] {
        guard !p.isEmpty else {
            return [SetupCheck("sleep", .unattended, "Stays awake", .unknown, "AgentShift couldn’t read this Mac’s power settings.")]
        }
        let pmset = "/usr/bin/pmset"
        var list: [SetupCheck] = []
        if let sleep = p["sleep"] {
            list.append(SetupCheck("sleep", .unattended, "Stays awake when plugged in", sleep == "0" ? .good : .attention,
                sleep == "0" ? "This Mac never sleeps on its own." : "It sleeps after \(sleep) minutes, which cuts off remote access.",
                fix: .admin([[pmset, "-c", "sleep", "0"]], undo: [[pmset, "-c", "sleep", sleep]])))
        }
        if let restart = p["autorestart"] {
            list.append(SetupCheck("autorestart", .unattended, "Turns back on after a power cut", restart == "1" ? .good : .attention,
                restart == "1" ? "It starts up again when the power returns." : "Someone has to press the power button before agents can work again.",
                fix: .admin([[pmset, "-a", "autorestart", "1"]], undo: [[pmset, "-a", "autorestart", restart]])))
        }
        if let display = p["displaysleep"] {
            list.append(SetupCheck("display", .unattended, "The screens turn off by themselves", display == "0" ? .attention : .good,
                display == "0" ? "They keep the graphics chip busy while nobody is looking." : "After \(display) minutes without use.",
                fix: .admin([[pmset, "-c", "displaysleep", "10"]], undo: [[pmset, "-c", "displaysleep", display]])))
        }
        if let low = p["lowpowermode"] ?? p["powermode"], low == "1" {
            let key = p["lowpowermode"] != nil ? "lowpowermode" : "powermode"
            list.append(SetupCheck("lowpower", .unattended, "Runs at full speed", .attention, "Low Power Mode is on, so builds and tests take longer.",
                fix: .admin([[pmset, "-c", key, "0"]], undo: [[pmset, "-c", key, "1"]])))
        }
        return list
    }

    func login(screen: Bool, ssh: Bool) -> SetupCheck {
        let vault = Shell.run("/usr/bin/fdesetup", ["status"]).output.contains("FileVault is On")
        let user = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.loginwindow.plist")?["autoLoginUser"] as? String
        return vault ? Self.fileVault(screen: screen, ssh: ssh, address: NetworkAddress.home(NetworkAddress.current()) ?? Self.address)
            : SetupCheck("login", .unattended, "Logs in by itself after a restart", user == NSUserName() ? .good : .attention,
                user == NSUserName() ? "It goes straight to your desktop." : "After a restart it waits at the login screen, and T3 Code can’t open. With automatic login, anyone at the Mac can get in.",
                fix: .guide(["Open Users & Groups.", "Next to “Automatically log in as”, choose \(NSFullUserName()).", "Type your password."], open: .users))
    }

    /// Since macOS 26, Remote Login can unlock the disk after a restart. So FileVault can stay on.
    static func fileVault(screen: Bool, ssh: Bool, address: String) -> SetupCheck {
        let unlock = "type ssh \(NSUserName())@\(address) and your password", missing = [ssh ? nil : "Remote Login", screen ? nil : "Screen Sharing"].compactMap { $0 }
        return SetupCheck("filevault", .unattended, "You can unlock it from another computer", missing.isEmpty ? .good : .attention,
            missing.isEmpty ? "FileVault is on, so a restart locks this Mac. On another computer in the same network, \(unlock). Then log in with Screen Sharing."
                : "FileVault keeps the disk safe if this Mac is stolen. But after a restart, agents can’t work until someone types the password. With \(missing.formatted(.list(type: .and))) on, you can do that from another computer.",
            fix: .guide(["Open Sharing and turn on \(missing.formatted(.list(type: .and))). For each, keep only your own account under “Allow access for”.",
                         "Connect this Mac with a network cable. Wi-Fi may not work while the disk is locked.",
                         "After a restart, go to another computer in the same network. In Terminal, \(unlock).",
                         "Then open this Mac with Screen Sharing and log in.",
                         "Rather have it log in alone? Turn off FileVault in Privacy & Security. Anyone who takes this Mac can then read its disk."], open: .sharing))
    }

    func startup(_ state: AppState?, _ preferences: Preferences) -> SetupCheck {
        let title = "T3 Code opens after a restart"
        guard let state else { return SetupCheck("startup", .unattended, title, .unknown, "Open the AgentShift app once to check this.") }
        if !state.opensAtLogin {
            return SetupCheck("startup", .unattended, title, .attention, "This turns on two settings: AgentShift opens at login, and it keeps T3 Code open.", fix: .openAtLogin)
        }
        return SetupCheck("startup", .unattended, title, preferences.keepT3CodeRunning ? .good : .attention,
            preferences.keepT3CodeRunning ? "AgentShift opens T3 Code at login and reopens it if it quits." : "AgentShift opens at login, but isn’t set to open T3 Code.",
            fix: .keepT3CodeRunning)
    }

    func updates() -> SetupCheck {
        let file = "/Library/Preferences/com.apple.SoftwareUpdate"
        let on = NSDictionary(contentsOfFile: file + ".plist")?["AutomaticallyInstallMacOSUpdates"] as? Bool ?? false
        let write = { (value: String) in ["/usr/bin/defaults", "write", file, "AutomaticallyInstallMacOSUpdates", "-bool", value] }
        return SetupCheck("updates", .unattended, "macOS doesn’t restart by surprise", on ? .attention : .good,
            on ? "Updates install by themselves, even while agents work. If you turn that off, security fixes stay automatic and you install macOS updates yourself."
               : "macOS updates wait for you.",
            fix: .admin([write("false")], undo: [write("true")]))
    }

    static func onePassword(_ use: GitHubKey.Use) -> SetupCheck {
        let title = "Commits work after a restart"
        if use.forGitHub {
            return SetupCheck(GitHubKey.id, .unattended, title, .attention,
                "They go through 1Password, which stays locked until someone unlocks it on this Mac’s screen. With its own GitHub key, this Mac doesn’t need 1Password for that.", fix: .ownKey)
        }
        let hosts = use.hosts.formatted(.list(type: .and))
        return SetupCheck(GitHubKey.id, .unattended, title, .attention,
            "Pushing to \(hosts) goes through 1Password, which stays locked until someone unlocks it on this Mac’s screen.",
            fix: .guide(["Ask an agent in T3 Code to “give this Mac its own SSH key for \(hosts), so it doesn’t need 1Password”.",
                         "Add the key it shows you to your account there."], open: .t3Code))
    }

    // MARK: Reachable

    func tunnel(_ snap: T3Snapshot, tailscale: Bool) -> SetupCheck {
        let title = "T3 Code works from outside your home"
        if snap.serverPID == nil { return SetupCheck("tunnel", .reach, title, .attention, "T3 Code isn’t running.", fix: .keepT3CodeRunning) }
        if !snap.tunnelConnected, tailscale {
            return SetupCheck("tunnel", .reach, title, .unknown, "This Mac is on Tailscale. If T3 Code doesn’t open on your phone, turn on Tailscale in T3 Code too, under Settings, then Sharing & access.")
        }
        return SetupCheck("tunnel", .reach, title, snap.tunnelConnected ? .good : .attention,
            snap.tunnelConnected ? "T3 Connect is running." : "T3 Connect isn’t running, so you may only reach T3 Code on your own network.",
            fix: .guide(["In T3 Code on this Mac, open Settings, then Sharing & access.", "Turn on T3 Connect and sign in. If you use Tailscale, you can turn that on instead."], open: .t3Code))
    }

    /// Never a problem by itself. What needs a screen, such as unlocking the disk, has its own check.
    func remoteScreen(_ on: Bool) -> SetupCheck {
        SetupCheck("screen", .reach, on ? "You can see its screen remotely" : "Screen Sharing is off", on ? .good : .unknown,
            on ? "Screen Sharing is on." : "Agents don’t need it. Turn it on if you want to see this Mac’s screen from another computer, for example to answer a question from macOS.",
            fix: .guide(["Do this at the Mac itself. It’s only needed once.",
                         "Open Sharing and turn on Screen Sharing.",
                         "Click the info button next to it. Under “Allow access for”, keep only your own account.",
                         "On your other Mac, open the Screen Sharing app and connect to \(Self.address).",
                         "That works on your home network. To reach it from anywhere, put both Macs on a private network such as Tailscale."], open: .sharing))
    }

    static var address: String {
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count)
        let host = String(cString: name)
        return host.hasSuffix(".local") || host.isEmpty ? host : host + ".local"
    }

    static func portOpen(_ port: UInt16) async -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    // MARK: Ready for agents

    func toolChecks() async -> [SetupCheck] {
        var list: [SetupCheck] = []
        let git = Shell.run("/usr/bin/xcode-select", ["-p"]).ok
        let name = Shell.run("/usr/bin/git", ["config", "--global", "--get", "user.email"]).ok
        list.append(SetupCheck("git", .agents, "Git is ready", git && name ? .good : .attention,
            git ? (name ? "Installed, with your name and email set." : "Installed, but it doesn’t know your name and email, so commits fail.") : "Apple’s developer tools aren’t installed.",
            fix: .guide(git ? ["Ask an agent in T3 Code to “set my Git name and email on this Mac”, and give it both."]
                            : ["Open Terminal on this Mac.", "Type xcode-select --install and press Return.", "Click Install in the window that opens."], open: git ? .t3Code : .app("com.apple.Terminal"))))
        if let gh = Shell.find("gh", home: paths.home) {
            let ok = Shell.run(gh, ["auth", "status"], timeout: 8).ok
            list.append(SetupCheck("gh", .agents, "GitHub is signed in", ok ? .good : .attention,
                ok ? "Agents can open and read pull requests." : "The GitHub tool isn’t signed in, or GitHub can’t be reached.", fix: .guide(["Open Terminal on this Mac.", "Type gh auth login and press Return.", "Pick GitHub.com, then sign in with your browser."], open: .app("com.apple.Terminal"))))
        } else {
            list.append(SetupCheck("gh", .agents, "GitHub is signed in", .attention, "The GitHub tool isn’t installed, so agents can’t open pull requests.",
                fix: Shell.find("brew", home: paths.home).map { .install([[$0, "install", "gh"]]) } ?? Self.getHomebrew))
        }
        let agents = [("claude", "Claude Code"), ("codex", "Codex"), ("opencode", "OpenCode"), ("grok", "Grok"), ("cursor-agent", "Cursor")]
            .filter { Shell.find($0.0, home: paths.home) != nil }.map(\.1)
        list.append(SetupCheck("providers", .agents, "A coding agent is installed", agents.isEmpty ? .attention : .good,
            agents.isEmpty ? "AgentShift didn’t find one." : agents.formatted(.list(type: .and)) + ".", fix: .guide(["In T3 Code, open Settings, then Providers.", "Pick the agent you use and follow its steps."], open: .t3Code)))
        list.append(helperTools())
        return list
    }

    static let getHomebrew = SetupCheck.Fix.guide(["Install Homebrew from brew.sh. It’s how agents add developer tools.", "Come back here, and AgentShift can install the rest."], open: nil)

    /// What agents reach for to look at pictures and data. Without them they lose time finding another way.
    func helperTools() -> SetupCheck {
        let title = "Agents have the tools they often need", python = "/usr/bin/python3"
        let magick = Shell.find("magick", home: paths.home) != nil
        // Without Apple's developer tools, this Python only opens a window asking to install them.
        let hasPython = Shell.run("/usr/bin/xcode-select", ["-p"]).ok
        let packages = !hasPython ? [] : [("numpy", "NumPy", "numpy"), ("PIL", "Pillow", "pillow")].filter { !Shell.run(python, ["-c", "import \($0.0)"]).ok }
        var commands: [[String]] = [], missing: [String] = []
        if !magick { missing.append("ImageMagick") }
        if !packages.isEmpty { missing += packages.map(\.1); commands.append([python, "-m", "pip", "install", "--user", "--disable-pip-version-check"] + packages.map(\.2)) }
        if missing.isEmpty { return SetupCheck("tools", .agents, title, .good, "They can work with pictures and data.") }
        let detail = "\(missing.formatted(.list(type: .and))) \(missing.count == 1 ? "isn’t" : "aren’t") installed. Agents use them to check pictures and data, and lose time working around it."
        if !magick {
            guard let brew = Shell.find("brew", home: paths.home) else { return SetupCheck("tools", .agents, title, .attention, detail, fix: Self.getHomebrew) }
            commands.insert([brew, "install", "imagemagick"], at: 0)
        }
        return SetupCheck("tools", .agents, title, .attention, detail, fix: .install(commands))
    }

    /// Runs the install commands one after another. Can take a few minutes.
    public func install(_ commands: [[String]]) throws {
        for command in commands {
            let r = Shell.run(command[0], Array(command.dropFirst()), timeout: 1200)
            if !r.ok { throw AgentShiftError(r.timedOut ? "It took too long, so AgentShift stopped it." : "\(command.joined(separator: " ")) didn’t work. " + (r.error.split(separator: "\n").last.map(String.init) ?? "")) }
        }
        ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Installed tools for agents", detail: "Installed \(Self.packages(commands))."))
    }

    /// `brew install jq` and `python3 -m pip install --user numpy` → "jq and numpy".
    static func packages(_ commands: [[String]]) -> String {
        commands.flatMap { $0.drop { $0 != "install" }.dropFirst().filter { !$0.hasPrefix("-") } }.formatted(.list(type: .and))
    }

    /// Whether T3 Code starts AgentShift's own tools for its agents.
    public static func isConnected(_ settings: [String: Any]?) -> Bool {
        (settings?["mcpServers"] as? [String: Any] ?? [:]).values.contains { server in
            guard let server = server as? [String: Any], server["enabled"] as? Bool ?? true else { return false }
            let command = (server["transport"] as? [String: Any])?["command"] as? String ?? server["command"] as? String ?? ""
            return (command as NSString).lastPathComponent == "agentshift"
        }
    }

    func t3Checks(_ snap: T3Snapshot, _ settings: [String: Any]?) -> [SetupCheck] {
        if snap.state == .notInstalled {
            return [SetupCheck("t3", .agents, "T3 Code is installed", .attention, "AgentShift didn’t find T3 Code’s data on this Mac.", fix: .guide(["Install T3 Code from t3.codes.", "Open it once."], open: nil))]
        }
        if case .unreadable(let why) = snap.state {
            return [SetupCheck("t3", .agents, "AgentShift can read T3 Code", .attention, why + " Cleanup leaves project folders alone until this works.", fix: .guide(["Update AgentShift. T3 Code changed how it stores things."], open: nil))]
        }
        var list: [SetupCheck] = []
        let nap = CFPreferencesCopyAppValue("NSAppSleepDisabled" as CFString, T3Code.bundleIDs[0] as CFString) as? Bool ?? false
        list.append(SetupCheck("nap", .agents, "macOS doesn’t slow T3 Code down", nap ? .good : .attention,
            nap ? "App Nap is off for T3 Code." : "This happens while its window is hidden. The fix applies the next time T3 Code opens.", fix: .stopT3CodeNap))
        let connected = Self.isConnected(settings)
        list.append(SetupCheck("connected", .agents, "Agents can use AgentShift", connected ? .good : .attention,
            connected ? "Ask one to start a shift or clean up, even from your phone." : "Once it’s connected to T3 Code, you can ask for a shift from any thread, even on your phone.",
            fix: .guide(["In AgentShift’s settings, open T3 Code and press “Copy message for T3 Code”.", "Paste the message into any thread in T3 Code and send it."], open: .t3Code)))
        let awake = settings?["keepAwakeWhileAgentsWork"] as? Bool ?? true
        let maintenance = "In T3 Code, on any device, open Settings, then Maintenance, for \(T3Code(paths: paths).macName())."
        if !awake {
            list.append(SetupCheck("t3awake", .agents, "T3 Code keeps this Mac awake", .attention, "Its own keep-awake setting is off.",
                fix: .guide([maintenance, "Turn on “Keep awake while agents work”."], open: .t3Code)))
        }
        if settings?["continueThreadsAfterServerUpdate"] as? Bool == false {
            list.append(SetupCheck("t3continue", .agents, "Agents carry on after a restart", .attention, "T3 Code doesn’t pick up the work a restart cut off.",
                fix: .guide([maintenance, "Turn on “Continue threads after restarts”."], open: .t3Code)))
        }
        let cleanup = settings?["storageCleanup"] as? [String: Any]
        let logs = cleanup?["logsAfterDays"] is NSNumber, artifacts = cleanup?["browserArtifactsAfterDays"] is NSNumber
        list.append(SetupCheck("t3storage", .agents, "T3 Code clears its old files", logs && artifacts ? .good : .attention,
            logs && artifacts ? "It removes old logs and browser files by itself." : "Its old logs and browser recordings are kept forever.",
            fix: .guide([maintenance, "Under “Artifacts and logs”, set days for “Delete old browser artifacts”. 30 is a good start.", "Do the same for “Delete old rotated logs”."], open: .t3Code)))
        return list
    }

    /// Timed when an agent in T3 Code asks, and remembered for the app, which macOS treats separately.
    func firstRunCheck() -> SetupCheck {
        let title = "New builds start without a delay"
        if FirstRun.startedByT3Code, let delay = FirstRun.measure(tool: AppLocation.tool) {
            try? store.save(FirstRun(delay: delay, measuredAt: Date()), to: FirstRun.file)
        }
        guard let last = (try? store.load(FirstRun.self, from: FirstRun.file)) ?? nil else {
            return SetupCheck("firstrun", .agents, title, .unknown, "Only T3 Code can time this. Ask an agent to check this Mac’s setup.")
        }
        let slow = last.delay >= FirstRun.slow, time = last.delay.formatted(.number.precision(.fractionLength(1...2)))
        return SetupCheck("firstrun", .agents, title, slow ? .attention : .good,
            slow ? "It checks each newly built program the first time it runs, which takes \(time) seconds here. That adds up for Swift, Rust or Go, and hardly matters for JavaScript. Skipping it means macOS no longer checks what agents build."
                 : "macOS lets T3 Code run what agents build right away.",
            fix: .guide(["Open Privacy & Security, then Developer Tools.",
                         "Click +, choose \(T3Code.appName) in Applications, and turn it on.",
                         "Quit and reopen T3 Code when no agent is working.",
                         "Ask an agent to “check this Mac’s setup”, so AgentShift can time it again."], open: .privacy("Privacy_DevTools")))
    }

    /// Only Claude Code has connectors, so Macs without its history skip this.
    func connectorCheck(_ snap: T3Snapshot) async -> SetupCheck? {
        let connectors = Connectors(paths: paths), title = "Agents load only what they use"
        let unused = connectors.unused(in: snap.projects)
        if unused.isEmpty {
            let off = snap.projects.filter { connectors.isOff(in: $0.root) }
            return off.isEmpty ? nil : SetupCheck("connectors", .agents, title, .good, "Connectors are off in \(Self.names(off)).")
        }
        return Self.connectors(unused)
    }

    static func connectors(_ unused: [Connectors.Unused]) -> SetupCheck {
        let one = unused.count == 1, agents = unused.map(\.agents).reduce(0, +), names = Self.names(unused.map(\.project))
        let most = unused.max { $0.tools < $1.tools }!, services = most.names
        // The well-known ones say more than whichever has the most tools.
        let known = ["Gmail", "Linear", "Google Drive", "Slack", "Notion", "Figma"].filter(services.contains).prefix(2)
        let examples = known.isEmpty ? "" : ", such as \(known.formatted(.list(type: .and)))"
        var check = SetupCheck("connectors", .agents, "Agents load only what they use", .attention,
            "Connectors let agents use your other accounts\(examples). None of the \(agents.formatted()) agents in \(one ? "this project" : "these projects") used one in the last 30 days, but each had to read a list of \(most.tools.formatted()) things connectors can do. This skips the list there. Nothing is deleted.",
            fix: .turnOffConnectors(unused.map(\.project.root)))
        check.problem = "\(names) \(one ? "doesn’t" : "don’t") need connectors"
        let list = services.count > 5 ? services.prefix(4) + ["\(services.count - 4) more"] : services
        check.facts = [
            Fact("After this", "New agents in \(names) start without \(list.isEmpty ? "your claude.ai connectors" : list.formatted(.list(type: .and))). That leaves them more room for the work itself, and each uses less of your Claude limit."),
            Fact("Stays the same", "Connectors keep working in every other project, on claude.ai and on your phone. You stay signed in everywhere, and your data isn’t touched. Tools set up on this Mac itself also stay on."),
            Fact("If you need one", "\(putBack) New agents have them again right away."),
        ]
        return check
    }

    static let putBack = "Press “Put back” under “Changed by AgentShift” on this page, or ask an agent to put it back."

    static func names(_ projects: [T3Project], limit: Int = 4) -> String {
        let names = projects.map(\.title), more = names.count - limit
        return (more > 1 ? names.prefix(limit) + ["\(more) more"] : names).formatted(.list(type: .and))
    }

    public func turnOffConnectors(_ roots: [String]) throws {
        guard !roots.isEmpty else { return }
        var undo = undoList(), done = undo.first { $0.id == "connectors" }?.folders ?? []
        defer { ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Turned off unused connectors", detail: "In \(done.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and))).")) }
        for root in roots {
            try Connectors.turnOff(in: root)
            if !done.contains(root) { done.append(root) }
            // Saved after every folder, so each one can be put back even if a later one fails.
            undo.removeAll { $0.id == "connectors" }
            undo.append(SetupUndo(id: "connectors", title: "Connectors off in \(done.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and)))", date: Date(), commands: [], folders: done))
            try store.save(undo, to: Self.undoFile)
        }
    }

    /// Remembers the last measurement, because Setup is often open while no agent is.
    func helpers(_ snap: T3Snapshot) -> SetupCheck? {
        let fresh = snap.serverPID.flatMap { AgentHelpers.measure(ProcessTable.current(), server: $0) }
        if let fresh { try? store.save(fresh, to: AgentHelpers.file) }
        let last = fresh ?? (try? store.load(AgentHelpers.self, from: AgentHelpers.file)) ?? nil
        return last.flatMap { Date().timeIntervalSince($0.measuredAt) < 7 * 86400 ? Self.helpers($0, memory: Int64(ProcessInfo.processInfo.physicalMemory)) : nil }
    }

    static func helpers(_ h: AgentHelpers, memory: Int64) -> SetupCheck? {
        guard h.isHeavy(memory: memory), !h.names.isEmpty else { return nil }
        let names = (h.names.count > 4 ? h.names.prefix(3) + ["\(h.names.count - 3) more"] : h.names).formatted(.list(type: .and))
        return SetupCheck("helpers", .agents, "Agents start light", .attention,
            "Each one starts its own copy of \(names), which together use \(Format.memory(h.perAgent)) of memory. Ten agents would use \(Format.memory(h.perAgent * 10)) of this Mac’s \(Format.memory(memory)).",
            fix: .guide(["Ask an agent in T3 Code to “set up these MCP servers only in the projects that use them: \(h.names.joined(separator: ", "))”.",
                         "Agents that are already open keep theirs until they close."], open: .t3Code))
    }

    /// Common on Macs set up from an older Intel Mac.
    func intelTools() -> SetupCheck? {
        guard IntelOnly.isAppleSilicon else { return nil }
        let tools = [("node", "Node"), ("bun", "Bun"), ("deno", "Deno"), ("python3", "Python"), ("claude", "Claude Code"), ("codex", "Codex"), ("opencode", "OpenCode"), ("gh", "GitHub’s tool"), ("rg", "ripgrep"), ("ffmpeg", "FFmpeg")]
        var found = tools.filter { Shell.find($0.0, home: paths.home).map(IntelOnly.check) ?? false }.map(\.1)
        // Homebrew itself is a script. Its folder tells which kind it installs.
        if Shell.find("brew", home: paths.home)?.hasPrefix("/usr/local/") == true { found.insert("Homebrew", at: 0) }
        return Self.intelTools(found)
    }

    static func intelTools(_ found: [String]) -> SetupCheck? {
        guard !found.isEmpty else { return nil }
        let names = found.formatted(.list(type: .and)), one = found.count == 1
        return SetupCheck("intel", .agents, "Tools are made for this Mac", .attention,
            "\(names) \(one ? "is" : "are") made for Intel Macs. \(one ? "It runs" : "They run") slower here, and \(one ? "stops" : "stop") working after macOS 27.",
            fix: .guide(["Ask an agent in T3 Code to “replace the Intel \(one ? "version" : "versions") of \(names) on this Mac with \(one ? "an Apple silicon one" : "Apple silicon ones")”.",
                         "Quit and reopen T3 Code when no agent is working, so agents find the new \(one ? "one" : "ones")."], open: .t3Code))
    }

    func synced(_ snap: T3Snapshot) -> SetupCheck? {
        guard !snap.projects.isEmpty else { return nil }
        let found = snap.projects.filter { project in
            project.root.contains("/Library/Mobile Documents/") || project.root.contains("/Library/CloudStorage/")
                || FileManager.default.isUbiquitousItem(at: URL(filePath: project.root))
        }
        return SetupCheck("synced", .agents, "Projects stay out of synced folders", found.isEmpty ? .good : .attention,
            found.isEmpty ? "iCloud and similar apps don’t sync them." : "\(found.map(\.title).formatted(.list(type: .and))) \(found.count == 1 ? "is" : "are") synced to the cloud, so every install and build is uploaded too.",
            fix: .guide(["Ask an agent in T3 Code to “move this project to ~/Projects”.", "Point T3 Code at the new folder."], open: .t3Code))
    }

    func disk(_ preferences: Preferences) -> SetupCheck {
        let s = MachineSampler().sample()
        let low = s.diskFree < Int64(preferences.lowDiskWarningGB) * 1_000_000_000
        return SetupCheck("disk", .agents, "Enough free space", low ? .attention : .good, "\(Format.bytes(s.diskFree)) free.", fix: .guide(["Open Clean up in AgentShift, or ask an agent to “clean up this Mac”."], open: nil))
    }

    // MARK: Changing settings

    /// Turns off App Nap for T3 Code. It applies the next time T3 Code opens.
    public static func stopT3CodeNap() {
        CFPreferencesSetAppValue("NSAppSleepDisabled" as CFString, true as CFBoolean, T3Code.bundleIDs[0] as CFString)
        CFPreferencesAppSynchronize(T3Code.bundleIDs[0] as CFString)
    }

    /// Applies every fix that needs an administrator. Without a password, macOS asks for it once on this Mac's screen.
    public func applyAdmin(_ checks: [SetupCheck], password: Data? = nil) throws {
        let fixes = checks.compactMap { check -> (SetupCheck, [[String]], [[String]])? in
            if case .admin(let commands, let undo) = check.fix { (check, commands, undo) } else { nil }
        }
        guard !fixes.isEmpty else { return }
        try runAsAdmin(fixes.flatMap(\.1), password: password, reason: "AgentShift wants to change \(fixes.count == 1 ? "a setting" : "\(fixes.count) settings") so this Mac can run without you.")
        var undo = undoList()
        for (check, _, commands) in fixes where !undo.contains(where: { $0.id == check.id }) {
            undo.append(SetupUndo(id: check.id, title: check.title, date: Date(), commands: commands))
        }
        try store.save(undo, to: Self.undoFile)
        ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Changed this Mac’s settings", detail: fixes.map(\.0.title).joined(separator: ", ") + "."))
    }

    public func undo(_ items: [SetupUndo], password: Data? = nil) throws {
        guard !items.isEmpty else { return }
        // Undo commands come from a file, so only allow the exact kinds AgentShift writes.
        guard items.flatMap(\.commands).allSatisfy(Self.isAllowed) else { throw AgentShiftError("The saved settings don’t look right, so AgentShift didn’t use them.") }
        for folder in items.flatMap({ $0.folders ?? [] }) { try Connectors.turnOn(in: folder) }
        for old in items.compactMap(\.gitKey) { try GitHubKey(paths: paths).undo(old) }
        if items.contains(where: \.needsPassword) { try runAsAdmin(items.flatMap(\.commands), password: password, reason: "AgentShift wants to put \(items.count == 1 ? "a setting" : "\(items.count) settings") back the way \(items.count == 1 ? "it was" : "they were").") }
        try store.save(undoList().filter { u in !items.contains { $0.id == u.id } }, to: Self.undoFile)
        ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Put settings back", detail: items.map(\.title).joined(separator: ", ") + "."))
    }

    /// Keeps the first one, which knows how things were before AgentShift.
    func remember(_ item: SetupUndo) throws {
        var list = undoList()
        if !list.contains(where: { $0.id == item.id }) { list.append(item) }
        try store.save(list, to: Self.undoFile)
    }

    static func isAllowed(_ command: [String]) -> Bool {
        if command.count == 4, command[0] == "/usr/bin/pmset", ["-a", "-c"].contains(command[1]),
           ["sleep", "displaysleep", "autorestart", "lowpowermode", "powermode"].contains(command[2]), Int(command[3]) != nil { return true }
        return command == ["/usr/bin/defaults", "write", "/Library/Preferences/com.apple.SoftwareUpdate", "AutomaticallyInstallMacOSUpdates", "-bool", "true"]
            || command == ["/usr/bin/defaults", "write", "/Library/Preferences/com.apple.SoftwareUpdate", "AutomaticallyInstallMacOSUpdates", "-bool", "false"]
    }

    public static func commandText(_ commands: [[String]]) -> String {
        commands.map { "sudo " + $0.map(quote).joined(separator: " ") }.joined(separator: "\n")
    }

    static func quote(_ word: String) -> String {
        word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/-_.:=".contains($0)) } ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func runAsAdmin(_ commands: [[String]], password: Data?, reason: String) throws {
        guard commands.allSatisfy(Self.isAllowed) else { throw AgentShiftError("AgentShift doesn’t recognize that change.") }
        if let password {
            for command in commands {
                // -S reads the password from input, so it never shows up in the list of running programs.
                let r = Shell.run(sudo, ["-S", "-k", "-p", "", "--"] + command, input: password + Data([0x0A]), timeout: 30)
                if !r.ok { throw AgentShiftError(r.error.contains("try again") || r.error.contains("incorrect") ? "That isn’t this Mac’s administrator password." : "macOS didn’t allow the change.") }
            }
            return
        }
        let script = commands.map { $0.map(Self.quote).joined(separator: " ") }.joined(separator: " && ")
        let escape = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let r = Shell.run("/usr/bin/osascript", ["-e", "do shell script \"\(escape(script))\" with prompt \"\(escape(reason))\" with administrator privileges"], timeout: 180)
        if r.ok { return }
        if r.error.contains("-128") { throw CancellationError() }
        throw AgentShiftError(r.timedOut ? "Nobody answered the password prompt on this Mac’s screen." : "macOS didn’t allow the change.")
    }
}
