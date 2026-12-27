import AgentShiftCore
import SwiftUI

struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Hero(on: model.showsShift) { ShiftHero(compact: true).padding(.horizontal, 16).padding(.vertical, 22) }
            VStack(alignment: .leading, spacing: 16) {
                // The main window shows these too, but it may not be open.
                if let message = model.message {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(message.title).fontWeight(.semibold)
                            Spacer()
                            Button("OK") { model.message = nil }.buttonStyle(QuietButton())
                        }
                        Text(message.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    if model.snapshot.agents.isEmpty {
                        Text(idleText).foregroundStyle(.secondary)
                    }
                    ForEach(model.snapshot.agents.prefix(4)) { AgentRow(agent: $0) }
                    if model.snapshot.agents.count > 4 { Text("and \(model.snapshot.agents.count - 4) more").foregroundStyle(.secondary) }
                }
                if let updates = model.updates, let version = updates.waiting {
                    HStack(alignment: .firstTextBaseline) {
                        Text("AgentShift \(version) is ready").fontWeight(.semibold)
                        Spacer()
                        Button("Update") { updates.check() }.buttonStyle(QuietButton())
                    }
                }
                HStack(spacing: 8) {
                    Button("Open AgentShift") { AppDelegate.showWindow(openWindow) }
                    if !model.toFix.isEmpty {
                        Button("\(model.toFix.count) to fix") { model.page = .setup; AppDelegate.showWindow(openWindow) }
                    }
                    Spacer()
                    Button("Quit") { model.quit() }
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule)
            }
            .font(.callout)
            .padding(16)
            .padding(.top, model.showsShift ? 0 : -8)
        }
        .frame(width: 330)
        .task { await model.refresh() }
    }

    private var idleText: String {
        switch model.snapshot.state {
        case .running: "No agents are working"
        case .notRunning: "T3 Code isn’t running"
        case .notInstalled: "T3 Code isn’t set up on this Mac yet"
        case .unreadable: "AgentShift can’t read what T3 Code is doing"
        }
    }
}
