import AgentShiftCore
import SwiftUI

struct SetupHero: View {
    @Environment(AppModel.self) private var model

    var body: some View { Statement(title: title, detail: detail) }

    private var title: String {
        if model.checks.isEmpty { return "Checking" }
        switch model.toFix.count {
        case 0: return "Ready to run alone"
        case 1: return "1 thing to fix"
        case let n: return "\(n) things to fix"
        }
    }
    private var detail: String {
        if model.checks.isEmpty { return "Looking at how \(model.macName) is set up." }
        if model.toFix.isEmpty { return "\(model.macName) can work for days without anyone near it." }
        let automatic = model.automaticFixes, yours = model.toFix.count - automatic.count
        if automatic.isEmpty { return "AgentShift shows you how." }
        let first = yours == 0 ? "AgentShift can do \(automatic.count == 1 ? "it" : "all of them") for you." : "AgentShift can do \(automatic.count), and shows you how to do the rest."
        return first + (automatic.contains(where: \.needsPassword) ? "\nmacOS asks for your password on this Mac’s screen." : "")
    }
}

struct SetupBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        let fixes = model.automaticFixes
        ActionBar {
            if model.isFixing {
                FloatingProgress(text: model.isInstalling ? "Installing. This can take a few minutes." : "Working on it…")
            } else {
                Button { model.checkAgain() } label: {
                    // Both words take up room, so nothing moves.
                    ZStack { Text("Check again").opacity(model.isRechecking ? 0 : 1); Text("Checking…").opacity(model.isRechecking ? 1 : 0) }
                }
                .buttonStyle(FloatingButton()).disabled(model.isRechecking).accessibilityLabel(model.isRechecking ? "Checking" : "Check again")
                // One alone has its own button in the list.
                if fixes.count > 1 {
                    Button("Fix \(fixes.count) for me") { confirming = true }.buttonStyle(FloatingButton(isMain: true)).disabled(model.isBusy || model.keyStep != nil)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.isFixing)
        .confirmationDialog("Fix \(fixes.count) things?", isPresented: $confirming) {
            Button("Fix \(fixes.count)") { model.fixAll(fixes) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(fixes.map(\.summary).joined(separator: "\n\n") + "\n\n“What changes?” on each one says how to undo it.")
        }
    }
}

struct SetupPage: View {
    @Environment(AppModel.self) private var model
    @State private var showsPassed = false
    @State private var showsIgnored = false
    /// The guide that's open. One at a time keeps the page short.
    @State private var guide: String?

    init(opened: String? = nil) { _guide = State(initialValue: opened) }

    var body: some View {
        let passed = model.checks.filter { $0.status != .attention }, yours = model.toFix.filter { !$0.isAutomatic }
        VStack(alignment: .leading, spacing: 30) {
            if model.checks.isEmpty { WaitingRows(count: 5) }
            if !model.automaticFixes.isEmpty {
                PageSection("AgentShift can do these", footer: "Away from \(model.macName)? Ask any agent in T3 Code to “fix this Mac’s setup”.") {
                    Panel { ForEach(model.automaticFixes) { SetupRow(check: $0, guide: $guide) } }
                }
            }
            if !yours.isEmpty { PageSection("You do these") { Panel { ForEach(yours) { SetupRow(check: $0, guide: $guide) } } } }
            if !model.undo.isEmpty {
                PageSection("Changed by AgentShift") {
                    Panel {
                        ForEach(model.undo) { item in
                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).fontWeight(.medium)
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button("Put back") { model.putBack([item]) }.buttonBorderShape(.capsule)
                            }
                            .rowPadding()
                        }
                    }
                }
            }
            if !passed.isEmpty || !model.ignored.isEmpty {
                VStack(spacing: 10) {
                    if !passed.isEmpty {
                        if model.toFix.isEmpty {
                            // Nothing to fix, so what's fine is the page.
                            Panel { ForEach(passed) { SetupRow(check: $0, guide: $guide) } }
                        } else {
                            Folded(title: "\(passed.count) already fine", id: "passed", isOpen: $showsPassed) { ForEach(passed) { SetupRow(check: $0, guide: $guide) } }
                        }
                    }
                    if !model.ignored.isEmpty {
                        Folded(title: "\(model.ignored.count) ignored", id: "ignored", isOpen: $showsIgnored) {
                            ForEach(model.ignored) { check in
                                HStack {
                                    Text(check.headline)
                                    Spacer()
                                    Button("Stop ignoring") { withAnimation(Theme.quick) { model.ignore(check, false) } }.buttonBorderShape(.capsule).probe("unignore:\(check.id)")
                                }
                                .rowPadding()
                            }
                        }
                    }
                }
            }
        }
        .disabled(model.isFixing)
        // Notices a change by itself, so nobody has to come back and press a button.
        .task(id: guide) {
            await model.checkSetup()
            while guide != nil, (try? await Task.sleep(for: .seconds(8))) != nil { await model.checkSetup() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.checkSetup() } }
    }
}

struct SetupRow: View {
    @Environment(AppModel.self) private var model
    var check: SetupCheck
    @Binding var guide: String?
    #if DEBUG
    /// For the click test, which can't move the real pointer.
    static var startsHovered = false
    @State private var hovering = SetupRow.startsHovered
    #else
    @State private var hovering = false
    #endif

    private var isOpen: Bool { guide == check.id && !(check.steps.isEmpty && check.facts.isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                if check.status != .attention {
                    Image(systemName: check.status == .good ? "checkmark" : "questionmark").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 14).padding(.top, 2).padding(.trailing, -4).accessibilityLabel(check.status == .good ? "Fine" : "Worth knowing")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(check.headline).fontWeight(.medium)
                    Text(check.detail).font(.callout).foregroundStyle(.secondary)
                    if !check.facts.isEmpty {
                        Button(action: toggle) { HStack(spacing: 5) { Text("What changes?"); Chevron(isOpen: isOpen) }.contentShape(.rect) }
                            .buttonStyle(.plain).font(.callout.weight(.medium)).probe("changes:\(check.id)").padding(.top, 2)
                            .accessibilityHint(isOpen ? "Hides the details" : "Shows what this does, what stays the same and how to undo it")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                button.buttonBorderShape(.capsule).overlay(alignment: .bottom) {
                    // Shown on hover, so ten rows don't mean ten more buttons to read. An overlay, so short rows stay short.
                    if check.needsFixing, hovering {
                        Button("Ignore", action: ignore).buttonStyle(QuietButton()).font(.callout)
                            .fixedSize()
                            .padding(.vertical, 3).padding(.horizontal, 6).contentShape(.rect).probe("ignore:\(check.id)")
                            .offset(y: 23)
                            .help("Setup stops counting this as a problem")
                    }
                }
            }
            if check.fix == .ownKey, let step = model.keyStep { KeyProgress(step: step) }
            if isOpen { if check.steps.isEmpty { FactList(facts: check.facts).probe("facts:\(check.id)").padding(.bottom, 4).transition(.opacity) } else { steps } }
        }
        .rowPadding(13)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .contextMenu { if check.needsFixing { Button("Ignore", action: ignore) } }
        .accessibilityActions { if check.needsFixing { Button("Ignore", action: ignore) } }
    }

    private func toggle() { withAnimation(Theme.quick) { guide = isOpen ? nil : check.id } }
    private func ignore() { withAnimation(Theme.quick) { model.ignore(check, true) } }

    @ViewBuilder private var button: some View {
        switch check.fix {
        case .admin, .stopT3CodeNap: Button("Fix") { model.fix(check) }
        case .openAtLogin, .keepT3CodeRunning: Button("Turn on") { model.fix(check) }
        case .install: Button("Install") { model.fix(check) }
        case .turnOffConnectors: Button("Turn off there") { model.fix(check) }
        case .guide: Button(isOpen ? "Hide steps" : "Show steps", action: toggle).probe("steps:\(check.id)")
        case .ownKey: if model.keyStep == nil { Button("Create key") { model.fix(check) } } else { Button("Cancel") { model.cancelKey() } }
        case nil: EmptyView()
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(check.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 12, alignment: .trailing)
                    Text(step).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if case .guide(_, let place?) = check.fix {
                Button(title(place)) { model.go(to: place) }.buttonBorderShape(.capsule).padding(.leading, 22).padding(.top, 4)
            }
        }
        .transition(.opacity)
    }

    private func title(_ place: SetupCheck.Place) -> String {
        switch place {
        case .settings: "Open System Settings"
        case .t3Code: "Open T3 Code"
        case .app(let id): "Open \(NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? "the app")"
        }
    }
}

/// Making the GitHub key, up to the one thing only a person can do.
struct KeyProgress: View {
    var step: GitHubKey.Step
    @State private var copied = false

    var body: some View {
        Group {
            switch step {
            case .working(let what):
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("\(what)…").foregroundStyle(.secondary) }
            case .approve(let code, let page):
                VStack(alignment: .leading, spacing: 10) {
                    Text("Enter this code on GitHub, here or on your phone:").fontWeight(.medium)
                    Text(code).font(.system(size: 26, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    HStack(spacing: 12) {
                        Button(copied ? "Open GitHub again" : "Copy code and open GitHub") {
                            AppModel.shared.pasteboard.clearContents()
                            AppModel.shared.pasteboard.setString(code, forType: .string)
                            copied = true
                            NSWorkspace.shared.open(page)
                        }
                        .buttonBorderShape(.capsule)
                        Text(page.absoluteString.replacingOccurrences(of: "https://", with: "")).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("GitHub calls this GitHub CLI and lists more access than AgentShift uses. It’s used once, to add the key, and then forgotten.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Waiting for you. The code works for 15 minutes.").foregroundStyle(.secondary) }
                }
            }
        }
        .padding(.bottom, 4)
        .transition(.opacity)
    }
}
