import AgentShiftCore
import ServiceManagement
import SwiftUI
import UserNotifications

@main
enum Main {
    static func main() {
        let arguments = CommandLine.arguments
        // Used by the agentshift command, because macOS only lets the app itself change this.
        if let i = arguments.firstIndex(of: "--open-at-login"), i + 1 < arguments.count {
            do {
                if arguments[i + 1] == "on" { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                let status = SMAppService.mainApp.status
                Setup(paths: .standard).saveAppState(AppState(opensAtLogin: status == .enabled))
                if arguments[i + 1] == "on", status != .enabled { throw AgentShiftError("macOS wants you to allow AgentShift in System Settings, General, Login Items.") }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(error.localizedDescription.utf8))
                exit(1)
            }
        }
        // A scroll bar that lies over the page, not beside it, where it would cut a strip off the yellow. For this app only,
        // and only until it quits. Someone who asked macOS to always show scroll bars keeps them.
        let bars = "AppleShowScrollBars", settings = UserDefaults.standard
        if settings.string(forKey: bars) != "Always" {
            settings.setVolatileDomain(settings.volatileDomain(forName: UserDefaults.argumentDomain).merging([bars: "WhenScrolling"]) { old, _ in old }, forName: UserDefaults.argumentDomain)
        }
        AgentShiftApp.main()
    }
}

struct AgentShiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("AgentShift", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 560, minHeight: 560)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 640, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) { if let updates = model.updates { Button("Check for Updates…") { updates.check() } } }
            CommandGroup(replacing: .appTermination) { Button("Quit AgentShift") { model.quit() }.keyboardShortcut("q") }
            CommandGroup(replacing: .help) {
                Button("Use AgentShift from T3 Code…") { model.settingsTab = .connect; delegate.openSettings?() }
                Button("What AgentShift Has Done") { model.showsActivity = true }
                Divider()
                Link("AgentShift on GitHub", destination: URL(string: "https://github.com/aldo555/agentshift")!)
                Link("Report a Problem", destination: URL(string: "https://github.com/aldo555/agentshift/issues/new/choose")!)
            }
            CommandMenu("Shift") {
                Button(model.showsShift ? "Shift Back to You" : "Shift to Agents") { model.shift(toAgents: !model.isOnShift) }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(model.isBusy)
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { i, page in
                    Button(page.rawValue) { model.page = page }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                }
                Divider()
                Button("Check Again") { model.checkAgain() }.keyboardShortcut("r").disabled(model.page == .shift || model.isBusy)
            }
        }

        MenuBarExtra {
            MenuPanel().environment(model)
        } label: {
            MenuIcon().environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings { SettingsView().environment(model) }
    }
}

/// The switch, small. It's always there, so it also keeps the ways to open a window for the parts of the app that aren't views.
private struct MenuIcon: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: model.showsShift ? "capsule.righthalf.filled" : "capsule.lefthalf.filled")
            .accessibilityLabel("\(model.macName) is \(model.showsShift ? "on shift" : "yours")")
            .onAppear {
                guard let delegate = NSApp.delegate as? AppDelegate ?? AppDelegate.shared else { return }
                delegate.openMain = { AppDelegate.showWindow(openWindow) }
                delegate.openSettings = { NSApp.setActivationPolicy(.regular); openSettings(); NSApp.activate() }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static private(set) weak var shared: AppDelegate?
    var openMain: (() -> Void)?
    var openSettings: (() -> Void)?

    static func showWindow(_ open: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        open(id: "main")
        NSApp.activate()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.shared = self
        UNUserNotificationCenter.current().delegate = self
    }

    /// "Running out of space" leads to where you can do something about it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { AppModel.shared.page = .cleanup; openMain?() }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let model = AppModel.shared, menu = NSMenu()
        let item = NSMenuItem(title: model.showsShift ? "Shift Back to You" : "Shift to Agents", action: model.isBusy || !model.hasLoaded ? nil : #selector(flip), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }
    @objc private func flip() { AppModel.shared.shift(toAgents: !AppModel.shared.isOnShift) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["AGENTSHIFT_RENDER"] {
            Task { await Renderer.run(to: URL(filePath: folder)) }
            return
        }
        #endif
        let updatedQuietly = Updates.reopenedQuietly()
        AppModel.shared.start()
        // Opened by macOS at login or by an agent: stay in the menu bar and leave the desktop alone.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if atLogin || updatedQuietly || CommandLine.arguments.contains("--in-background") {
            DispatchQueue.main.async {
                NSApp.windows.filter(\.canBecomeMain).forEach { $0.close() }
                NSApp.setActivationPolicy(.accessory)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, window.canBecomeMain else { return }
            MainActor.assumeIsolated {
                // With no window open, AgentShift lives in the menu bar only.
                if !NSApp.windows.contains(where: { $0 !== window && $0.canBecomeMain && $0.isVisible }) { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) { AppModel.shared.willQuit() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
