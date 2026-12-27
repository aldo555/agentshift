import AgentShiftCore
import SwiftUI

enum Count {
    static func apps(_ n: Int) -> String { n == 1 ? "1 app" : "\(n) apps" }
}

struct ShiftHero: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 16 : 28) {
            Statement(title: "\(model.macName) is \(model.showsShift ? "on shift" : "yours")", detail: detail, size: compact ? 19 : 40)
            ShiftSwitch(on: model.showsShift, busy: model.isBusy || !model.hasLoaded, height: compact ? 50 : 72) { model.shift(toAgents: $0) }
                .frame(maxWidth: 420)
                .fadesUnderToolbar()
            // Below the switch, so it never moves under your pointer.
            if model.showsFreed {
                FreedFigures(freed: model.freed, size: compact ? 17 : 28).fadesUnderToolbar().transition(.opacity)
            }
        }
    }

    private var detail: String {
        if model.isSwitching {
            if model.step.isEmpty { return model.showsShift ? "Starting the shift…" : "Ending the shift…" }
            return "\(model.showsShift ? "Closing" : "Reopening") \(model.step)…"
        }
        if let session = model.session {
            let time = Format.duration(Date().timeIntervalSince(session.startedAt))
            let closed = model.stillClosed.count
            return closed == 0 ? "Nothing had to close. Started \(time) ago." : "\(Count.apps(closed)) closed. \(closed == 1 ? "It reopens" : "They reopen") when you shift back."
        }
        guard model.hasLoaded else { return "Checking what’s open…" }
        let count = model.toClose.count
        return count == 0 ? "Nothing needs to close." : "Shift to agents to close \(Count.apps(count)) and free \(Format.memory(model.toClose.reduce(0) { $0 + $1.app.memory }))."
    }
}

struct ShiftPage: View {
    @Environment(AppModel.self) private var model
    @Namespace private var tiles

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            MachineNow()
            if model.isOnShift, !model.isSwitching || !model.showsShift {
                if let advice = model.power.advice {
                    Label(advice, systemImage: model.power.onBattery ? "powerplug" : "laptopcomputer")
                        .foregroundStyle(model.power.canStayAwake ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ShiftExtras()
                agents
                if !model.stillClosed.isEmpty {
                    AppSection("Closed", hint: model.isSwitching ? nil : "Click an app to open it now") {
                        ForEach(model.stillClosed) { app in
                            let state = progress(app.name)
                            AppTile(name: app.name, path: app.path, note: app.memory.map(Format.memory), look: state == .done ? .normal : state == .now ? .busy : .away, badge: "arrow.up") { model.reopen(app) }
                                .matchedGeometryEffect(id: app.id, in: tiles)
                                .help("Opens \(app.name), and keeps it open next time")
                        }
                    }
                }
                if !model.plan.isEmpty {
                    AppSection("Open") {
                        ForEach(model.plan) { AppTile(name: $0.app.name, path: $0.app.path).matchedGeometryEffect(id: $0.id, in: tiles).help("\($0.app.name). \($0.advice.reason).") }
                    }
                }
            } else {
                if !model.toClose.isEmpty {
                    AppSection("Closes", hint: model.isSwitching ? nil : "Click an app to keep it open") { ForEach(model.toClose) { tile($0, moveTo: .keep) } }
                }
                if !model.toKeep.isEmpty {
                    AppSection("Stays open", hint: model.toClose.isEmpty ? "Click an app to close it during shifts" : nil) { ForEach(model.toKeep) { tile($0, moveTo: .close) } }
                }
                ShiftExtras()
                if !model.snapshot.agents.isEmpty || model.snapshot.state != .running { agents }
            }
            if !model.hasLoaded { WaitingRows() }
        }
        .allowsHitTesting(!model.isSwitching)
    }

    private enum Progress { case waiting, now, done }
    private func progress(_ name: String) -> Progress {
        guard model.isSwitching else { return .waiting }
        return model.step == name ? .now : model.handled.contains(name) ? .done : .waiting
    }

    private func tile(_ item: PlannedApp, moveTo choice: AppChoice) -> some View {
        let locked = item.advice.locked, state = progress(item.app.name)
        return AppTile(name: item.app.name, path: item.app.path, look: choice == .close ? .normal : state == .done ? .away : state == .now ? .busy : .normal,
                       badge: choice == .keep ? "pin.fill" : "xmark", action: locked ? nil : {
            withAnimation(.smooth(duration: 0.35)) { model.setChoice(choice, for: item) }
        })
        .matchedGeometryEffect(id: item.id, in: tiles)
        .help(locked ? "\(item.app.name) always stays open. \(item.advice.reason)." : "\(item.app.name) uses \(Format.memory(item.app.memory)) of memory. \(item.advice.reason).")
        .accessibilityHint(locked ? "Always stays open" : choice == .keep ? "Keeps it open during a shift" : "Closes it during a shift")
    }

    @ViewBuilder private var agents: some View {
        PageSection("Agents") {
            if model.snapshot.agents.isEmpty {
                Text(idleText).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Panel { ForEach(model.snapshot.agents) { AgentRow(agent: $0).rowPadding(10) } }
            }
        }
    }

    private var idleText: String {
        switch model.snapshot.state {
        case .notInstalled: "T3 Code isn’t set up on this Mac yet."
        case .notRunning: "T3 Code isn’t running."
        case .running: "No agents are working. Start a thread in T3 Code and it shows up here."
        case .unreadable: "T3 Code is running, but AgentShift can’t read what it’s doing. Clean up leaves your projects alone until it can."
        }
    }
}

/// What a shift does besides closing apps, and during one, what came of it.
struct ShiftExtras: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = model.effects
        if !rows.isEmpty {
            PageSection(model.isOnShift ? "So far this shift" : "Also during a shift") {
                SettingsLink { Text("Change") }.buttonStyle(QuietButton()).accessibilityLabel("Change what else a shift does")
            } content: {
                Panel {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.what)
                            Spacer()
                            if let result = row.result { Text(result).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText()) }
                        }
                        .rowPadding(9)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct AppSection<Tiles: View>: View {
    var title: String
    var hint: String?
    var tiles: Tiles
    init(_ title: String, hint: String? = nil, @ViewBuilder tiles: () -> Tiles) { self.title = title; self.hint = hint; self.tiles = tiles() }

    var body: some View {
        PageSection(title) {
            if let hint { Text(hint) }
        } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6, alignment: .top)], alignment: .leading, spacing: 6) { tiles }
                .padding(.horizontal, -Theme.inset)
        }
    }
}

struct AppTile: View {
    enum Look { case normal, busy, away }
    var name: String
    var path: String
    /// A second line, such as how much memory it gave back.
    var note: String?
    var look = Look.normal
    /// What a click does, shown on the icon under the pointer.
    var badge: String?
    var action: (() -> Void)?
    #if DEBUG
    /// For pictures, which have no pointer.
    static var startsHovered: String?
    #endif
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let action {
            Button(action: action) { face }.buttonStyle(Press()).onHover { hovering = $0 }.probe("app:\(name)")
                #if DEBUG
                .onAppear { hovering = Self.startsHovered == name }
                #endif
        } else {
            face
        }
    }

    private struct Press: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private var gone: Bool { look == .away && !hovering }

    private var face: some View {
        VStack(spacing: 6) {
            Image(nsImage: AppIcons.of(path)).resizable().interpolation(.high)
                .frame(width: 56, height: 56)
                .saturation(gone ? 0 : 1)
                .opacity(gone ? 0.55 : 1)
                .scaleEffect(gone && !reduceMotion ? 0.9 : 1)
                .modifier(Breathing(on: look == .busy))
                .overlay(alignment: .topTrailing) {
                    if hovering, let badge {
                        Image(systemName: badge).font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
                            .glassEffect(.regular, in: .circle)
                            .offset(x: 6, y: -4)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }
                .accessibilityHidden(true)
            VStack(spacing: 1) {
                Text(name)
                    .foregroundStyle(look == .away ? .secondary : .primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: note == nil)
                if let note { Text(note).fontWeight(.medium).monospacedDigit() }
            }
            .font(.system(size: 11))
        }
        .padding(.top, 10).padding(.bottom, note == nil ? 2 : 8).padding(.horizontal, 5)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 16))
        .contentShape(.rect(cornerRadius: 16))
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.smooth(duration: 0.35), value: look)
    }
}

/// Each icon is loaded once. A new image every few seconds would make macOS draw all of them again.
@MainActor
private enum AppIcons {
    private static var known: [String: NSImage] = [:]
    static func of(_ path: String) -> NSImage {
        if let icon = known[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        known[path] = icon
        return icon
    }
}

/// Marks the app that's closing or opening right now.
private struct Breathing: ViewModifier {
    var on: Bool
    @State private var dim = false
    func body(content: Content) -> some View {
        content.opacity(on && dim ? 0.4 : 1)
            .animation(on ? .easeInOut(duration: 0.45).repeatForever() : .easeOut(duration: 0.2), value: dim)
            .onChange(of: on, initial: true) { dim = on }
    }
}

struct AgentRow: View {
    var agent: T3Agent
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(agent.title).lineLimit(1)
            if let project = agent.project, project != "No project" { Text(project).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 12)
            if agent.needsYou {
                Label("Waiting for you", systemImage: "hand.raised.fill").foregroundStyle(.orange).fontWeight(.medium).fixedSize()
            } else {
                Text("\(agent.statusText)\(agent.startedAt.map { ", \(Format.duration(Date().timeIntervalSince($0)))" } ?? "")")
                    .foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Whether this Mac can take more work: in words first, then the numbers behind it.
struct MachineNow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.stats
        PageSection("\(model.macName) right now") {
            // Always one line in the same place, because it comes and goes and the apps below shouldn't jump.
            if let worst = model.strain.first {
                Label(worst, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.primary, .orange).lineLimit(1)
                    .help(model.strain.joined(separator: "\n")).accessibilityLabel(model.strain.joined(separator: " "))
            } else if model.hasLoaded {
                Text(s.hasRoom ? "Room for more agents" : "Busy, but keeping up")
            }
        } content: {
            Panel {
                HStack(alignment: .top, spacing: 24) {
                    gauge("\(Int(s.cpuPercent.rounded()))%", "of the processor in use", s.cpuPercent / 100)
                    gauge(Format.memory(s.memoryUsed), "of \(Format.memory(s.memoryTotal)) memory in use", s.memoryFraction)
                    gauge(Format.bytes(s.diskFree), "of \(Format.bytes(s.diskTotal)) disk free", 1 - s.diskFreeFraction)
                }
                .rowPadding(14)
            }
            .redacted(reason: model.hasLoaded ? [] : .placeholder)
        }
    }

    // No animation: these change every few seconds, and drawing that costs more than all the rest of the page.
    private func gauge(_ value: String, _ label: String, _ full: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.sign(20)).monospacedDigit().lineLimit(1)
            Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.09))
                    Rectangle().fill(.primary.opacity(0.72)).frame(width: max(2, g.size.width * min(1, max(0, full))))
                }
                .clipShape(.capsule)
            }
            .frame(height: 6).padding(.top, 8).unredacted()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
