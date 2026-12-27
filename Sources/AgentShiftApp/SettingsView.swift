import AgentShiftCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            Tab("General", systemImage: "gearshape", value: AppModel.SettingsTab.general) { GeneralSettings() }
            Tab("Automatic", systemImage: "clock.arrow.2.circlepath", value: AppModel.SettingsTab.automatic) { AutomaticSettings() }
            Tab("Clean up", systemImage: "internaldrive", value: AppModel.SettingsTab.cleanup) { CleanupSettings() }
            Tab("T3 Code", systemImage: "terminal", value: AppModel.SettingsTab.connect) { ConnectSettings() }
        }
        .frame(width: 560)
    }
}

/// An agent can pick a value that isn't in the list, so the current one is always offered.
private func choices(_ usual: [Int], _ current: Int) -> [Int] { Set(usual + [current]).sorted() }

private struct Note: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Starting up") {
                Toggle("Open AgentShift at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Toggle(isOn: $model.preferences.keepT3CodeRunning) {
                    Text("Keep T3 Code open")
                    Text("Opens T3 Code when AgentShift starts, and again if it quits or crashes.")
                }
            }
            if let updates = model.updates {
                Section("Updates") {
                    Toggle(isOn: $model.preferences.installUpdates) {
                        Text("Install updates automatically")
                        Text("AgentShift looks for a new version on GitHub once a day. It installs when nobody is using the app, and a shift stays on. When this is off, it asks first.")
                    }
                    LabeledContent("This is AgentShift \(AgentShift.version)") {
                        Button(updates.waiting.map { "Update to \($0)…" } ?? "Check now") { updates.check() }
                    }
                }
            }
            Section("While agents work") {
                Toggle(isOn: $model.preferences.takeTurns) {
                    Text("Take turns with heavy jobs")
                    Text("Agents start builds, typechecks and tests through AgentShift, which runs up to \(Turns(paths: model.paths).limit) at once. All of them finish sooner than if they ran together.")
                }
            }
            Section("During a shift") {
                Toggle(isOn: $model.preferences.keepAwake) {
                    Text("Keep this Mac awake")
                    if model.power.hasBattery { Text("On battery, only above \(PowerState.low)%.") }
                }
                Toggle(isOn: $model.preferences.hideCrashDialogs) {
                    Text("Hide crash messages")
                    Text("Stops “quit unexpectedly” windows from piling up. Takes effect from the next shift.")
                }
                Toggle(isOn: $model.preferences.pausePhotoAnalysis) {
                    Text("Pause photo analysis")
                    Text("macOS scans your photos when nobody is at the Mac. This stops it when it gets busy, and lets it continue after the shift.")
                }
                Toggle(isOn: $model.preferences.stopLeftovers) {
                    Text("Stop programs agents leave behind")
                    Text("Only ones whose agent is gone, that are over an hour old and have done nothing for 10 minutes. Dev servers are left alone.")
                }
                Toggle(isOn: $model.preferences.cleanWhenLow) {
                    Text("Clean up when space runs low")
                    Text("Below \(model.preferences.lowDiskWarningGB) GB, clears what Clean up marks as safe.")
                }
                Toggle("Stay on shift after a restart", isOn: $model.preferences.staysInAgentModeAfterRestart)
            }
        }
        .formStyle(.grouped)
    }
}

struct AutomaticSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle(isOn: $model.preferences.autoAgentMode) {
                    Text("Start a shift when I’m away")
                    Text("Only when an agent is working and nobody has touched the keyboard or mouse\(model.power.hasBattery ? ", and never on battery" : ""). If you end the shift from a thread, this waits until the Mac is used again.")
                }
                Picker("After", selection: $model.preferences.autoAgentModeMinutes) {
                    ForEach(choices([10, 20, 30, 60, 120], model.preferences.autoAgentModeMinutes), id: \.self) { Text($0 % 60 != 0 ? "\($0) minutes" : $0 == 60 ? "1 hour" : "\($0 / 60) hours").tag($0) }
                }
                .disabled(!model.preferences.autoAgentMode)
            }
            Section {
                Toggle(isOn: $model.preferences.autoReturn) {
                    Text("End the shift when I return")
                    Text("Reopens your apps when you use this Mac’s keyboard or mouse. Agents clicking around don’t count.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct CleanupSettings: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker(selection: $model.preferences.staleProjectDays) {
                    ForEach(choices([14, 30, 60, 90], model.preferences.staleProjectDays), id: \.self) { Text("\($0) days").tag($0) }
                } label: {
                    Text("A project is old after")
                    Text("Dependencies in old projects are ticked for you. Newer ones are listed, but you decide.")
                }
            }
            Section {
                Toggle("Tell me when space is running out", isOn: $model.preferences.lowDiskAlert)
                Picker("Below", selection: $model.preferences.lowDiskWarningGB) { ForEach(choices([10, 20, 50, 100], model.preferences.lowDiskWarningGB), id: \.self) { Text("\($0) GB").tag($0) } }
                    .disabled(!model.preferences.lowDiskAlert && !model.preferences.cleanWhenLow)
            }
            Section("Project folders") {
                Note("AgentShift already looks in every T3 Code project. Add a folder to include the projects inside it.")
                ForEach(model.preferences.extraProjectFolders, id: \.self) { folder in
                    HStack {
                        Text(model.paths.display(folder)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { model.preferences.extraProjectFolders.removeAll { $0 == folder } }
                    }
                }
                Button("Add folder…") { choosing = true }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result, !model.preferences.extraProjectFolders.contains(url.path) { model.preferences.extraProjectFolders.append(url.path) }
        }
    }
}

struct ConnectSettings: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false
    var body: some View {
        Form {
            Section("Use AgentShift from T3 Code") {
                if model.isConnected {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Color.primary, .white, .green).fontWeight(.medium)
                    Note("Ask from any thread, even on your phone: “turn the shift on”, “keep Raycast open” or “why is this Mac slow?” To connect again, send this message.")
                } else {
                    Note("Paste this message into any thread in T3 Code and send it. After that you can ask for things there, even on your phone: “turn the shift on”, “keep Raycast open” or “why is this Mac slow?”")
                }
                Text(model.connectPrompt).textSelection(.enabled).font(.callout.monospaced()).padding(.vertical, 2)
                Button(copied ? "Copied" : "Copy message for T3 Code", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    model.copy(model.connectPrompt)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                Note("Agents can do everything the app does. They need your OK to clean anything that isn’t marked safe, and your password for some Setup fixes.")
            }
            Section("Terminal") {
                Note("Adds an agentshift command, so you can do the same things by typing.")
                Button("Install command") { model.installCommand() }
            }
        }
        .formStyle(.grouped)
    }
}
