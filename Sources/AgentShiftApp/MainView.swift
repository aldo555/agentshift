import AgentShiftCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)
    /// Whether the toolbar still has the hero under it, which can be yellow.
    @State private var isOverHero = true
    @State private var heroHeight: CGFloat = 260
    @Environment(\.colorScheme) private var scheme
    private var isOnYellow: Bool { model.showsShift && isOverHero }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 0) {
                Hero(on: model.showsShift) {
                    Group {
                        switch model.page {
                        case .shift: ShiftHero()
                        case .cleanup: CleanupHero()
                        case .setup: SetupHero()
                        case .slowdowns: SlowdownsHero()
                        }
                    }
                    .padding(.horizontal, Theme.margin)
                    .padding(.top, 26).padding(.bottom, 32)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heroHeight = $0 }
                Group {
                    switch model.page {
                    case .shift: ShiftPage()
                    case .cleanup: CleanupPage()
                    case .setup: SetupPage()
                    case .slowdowns: SlowdownsPage()
                    }
                }
                .pageBody(onShift: model.showsShift)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: model.showsFreed)
        }
        .scrollPosition($position)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < heroHeight - 20 } action: { isOverHero = $1 }
        .onChange(of: model.page) { position = ScrollPosition(edge: .top) }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            switch model.page {
            case .shift: EmptyView()
            case .cleanup: CleanupBar()
            case .setup: SetupBar()
            case .slowdowns: SlowdownsBar()
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Page", selection: $model.page) {
                    ForEach(Page.allCases) { page in
                        Text(page == .setup && !model.toFix.isEmpty ? "Setup \(model.toFix.count)" : page.rawValue)
                            .accessibilityLabel(page == .setup && !model.toFix.isEmpty ? "Setup, \(model.toFix.count) to fix" : page.rawValue)
                            .tag(page)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .environment(\.colorScheme, isOnYellow ? .light : scheme)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Activity", systemImage: "clock") { model.showsActivity.toggle() }
                    .help("What AgentShift has done")
                    .popover(isPresented: $model.showsActivity, arrowEdge: .bottom) { ActivityList().frame(width: 380, height: 440) }
                SettingsLink { Label("Settings", systemImage: "gearshape") }.help("Settings")
            }
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(isOnYellow ? .hidden : .automatic, for: .windowToolbar)
        .background { BarLook(light: isOnYellow) }
        .alert(model.message?.title ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } }), presenting: model.message) { _ in
            Button("OK") {}
        } message: { Text($0.text) }
        .onAppear { NSApp.setActivationPolicy(.regular) }
    }
}

/// Dark symbols in the toolbar while there's yellow under it, whatever this Mac's own look is.
private struct BarLook: NSViewRepresentable {
    var light: Bool

    final class Probe: NSView {
        var light = false { didSet { if light != oldValue { apply() } } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }
        func apply() { window?.standardWindowButton(.closeButton)?.superview?.superview?.appearance = light ? NSAppearance(named: .aqua) : nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.light = light }
}

extension View {
    /// Everything below the hero.
    func pageBody(onShift: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.margin)
            .padding(.top, onShift ? 28 : 4).padding(.bottom, 28)
            .frame(maxWidth: Theme.width)
            .frame(maxWidth: .infinity)
    }
}

// MARK: Activity

struct ActivityList: View {
    @Environment(AppModel.self) private var model

    /// The same thing several times in a row is one line with a count.
    private struct Line: Identifiable { var entry: ActivityEntry; var times = 1; var id: UUID { entry.id } }

    private var days: [(day: Date, lines: [Line])] {
        Dictionary(grouping: model.activity) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }.map { day, entries in
            (day, entries.reduce(into: [Line]()) { lines, entry in
                if let last = lines.indices.last, lines[last].entry.title == entry.title { lines[last].times += 1 } else { lines.append(Line(entry: entry)) }
            })
        }
    }

    var body: some View {
        if model.activity.isEmpty {
            ContentUnavailableView("Nothing yet", systemImage: "clock", description: Text("Every app AgentShift closes, setting it changes and thing it cleans shows up here."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(days, id: \.day) { day, lines in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(name(day)).font(.headline).accessibilityAddTraits(.isHeader)
                            ForEach(lines) { line in
                                let entry = line.entry
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(line.times > 1 ? "\(entry.title), \(line.times) times" : entry.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 12)
                                        Text(entry.date.formatted(date: .omitted, time: .shortened)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                    if !entry.detail.isEmpty {
                                        Text(entry.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }

    private func name(_ day: Date) -> String {
        let calendar = Calendar.current
        return calendar.isDateInToday(day) ? "Today" : calendar.isDateInYesterday(day) ? "Yesterday" : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
