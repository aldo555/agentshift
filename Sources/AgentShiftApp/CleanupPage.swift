import AgentShiftCore
import SwiftUI

struct CleanupHero: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 28) {
            Statement(title: title, detail: detail)
            if model.report != nil, model.stats.diskTotal > 0 {
                DiskBar(total: model.stats.diskTotal, free: model.stats.diskFree, cleaning: model.isScanning ? 0 : model.selectedBytes).frame(maxWidth: 420)
            }
        }
    }

    private var title: String {
        if model.isScanning { return "Looking around" }
        if model.isCleaning { return "Cleaning" }
        if let freed = model.justCleaned { return freed > 0 ? "\(Format.bytes(freed)) freed" : "Done" }
        guard let report = model.report else { return "Make some room" }
        if report.items.isEmpty { return "All clean" }
        return model.selectedItems.isEmpty ? "Pick what to clean" : model.selectedBytes > 0 ? "\(Format.bytes(model.selectedBytes)) to clean" : "Ready to clean"
    }

    private var detail: String {
        if model.isScanning { return "This can take a minute. Nothing is deleted." }
        if model.isCleaning { return "Each thing is checked again right before it goes." }
        if model.justCleaned != nil { return "\(model.macName) has \(Format.bytes(model.stats.diskFree)) free now." }
        guard let report = model.report else { return "AgentShift finds what piled up, and you choose what goes." }
        if report.items.isEmpty { return "Nothing worth deleting. Scanned \(report.scannedAt.formatted(.relative(presentation: .named)))." }
        return model.selectedItems.promise ?? "Click a row to see what it is and what happens when it goes."
    }
}

/// The whole disk, and what cleaning would give back. Follows the boxes you tick.
struct DiskBar: View {
    var total: Int64
    var free: Int64
    var cleaning: Int64

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                let width = g.size.width, used = max(0, total - free), part = min(cleaning, used)
                let clean = part == 0 ? 0 : max(5, width * CGFloat(part) / CGFloat(total)), rest = max(0, width * CGFloat(used) / CGFloat(total) - clean)
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.09))
                    Rectangle().fill(.primary.opacity(0.30)).frame(width: rest)
                    Rectangle().fill(.primary).frame(width: max(0, clean - 2)).offset(x: rest + 2)
                }
                .clipShape(.capsule)
            }
            .frame(height: 12)
            HStack {
                Text("\(Format.bytes(free)) free")
                Spacer()
                if cleaning > 0 { Text("\(Format.bytes(free + cleaning)) after cleaning").foregroundStyle(Color.primary).fontWeight(.medium).transition(.opacity) }
            }
            .font(.callout).monospacedDigit().foregroundStyle(.primary.opacity(0.64)).contentTransition(.numericText())
        }
        .animation(.smooth(duration: 0.4), value: cleaning)
        .animation(.smooth(duration: 0.4), value: free)
        .accessibilityElement(children: .combine)
    }
}

struct CleanupBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        ActionBar {
            if model.isScanning || model.isCleaning {
                FloatingProgress(text: model.step.isEmpty ? (model.isScanning ? "Starting…" : "Checking what’s in use…") : "\(model.step)…")
            } else if model.report == nil {
                Button("Scan this Mac") { model.scan() }.buttonStyle(FloatingButton(isMain: true))
            } else {
                Button("Scan again") { model.scan() }.buttonStyle(FloatingButton()).disabled(model.isBusy)
                if model.report?.items.isEmpty == false {
                    Button(count == 1 ? "Clean 1 item" : "Clean \(count) items") { confirming = true }
                        .buttonStyle(FloatingButton(isMain: true)).disabled(count == 0 || model.isBusy)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.isScanning || model.isCleaning)
        .confirmationDialog(count == 1 ? "Clean 1 item?" : "Clean \(count) items?", isPresented: $confirming) {
            Button("Clean", role: .destructive) { model.clean() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(model.selectedItems.confirmation) }
    }

    private var count: Int { model.selectedItems.count }
}

struct CleanupPage: View {
    @Environment(AppModel.self) private var model
    /// The item whose details show. One at a time keeps the page short.
    @State private var opened: String?

    init(opened: String? = nil) { _opened = State(initialValue: opened) }

    var body: some View {
        if let report = model.report {
            VStack(alignment: .leading, spacing: 30) {
                if let warning = report.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary, .orange).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(CleanupItem.Verdict.allCases, id: \.self) { verdict in
                    let items = report.items.filter { $0.verdict == verdict }.sorted { $0.bytes > $1.bytes }
                    if !items.isEmpty {
                        PageSection(verdict.title, note: verdict.note) {
                            // Never offered for what can't come back.
                            if verdict == .safe || verdict == .soon { TickAll(items: items) }
                        } content: {
                            Panel { ForEach(items) { CleanupRow(item: $0, opened: $opened) } }
                        }
                    }
                }
                if !report.notes.isEmpty {
                    PageSection("Big, but left alone") {
                        Panel { ForEach(report.notes) { NoteRow(note: $0) } }
                    }
                }
                Text("Scanned \(report.scannedAt.formatted(.relative(presentation: .named))).").font(.callout).foregroundStyle(.secondary)
            }
            .disabled(model.isCleaning || model.isScanning)
            .opacity(model.isScanning ? 0.4 : 1)
            .animation(.smooth(duration: 0.3), value: model.isScanning)
        } else {
            PageSection(model.isScanning ? "Looking for" : "What it looks for") {
                Preview(items: [
                    .init(symbol: "shippingbox", title: "Old dependencies", text: "Packages in projects you haven’t used for a while. Your code stays."),
                    .init(symbol: "arrow.down.circle", title: "Spare downloads", text: "Copies that npm, Homebrew, Gradle and others keep. They come back when needed."),
                    .init(symbol: "iphone", title: "Simulators and builds", text: "Ones that can’t start any more, and leftovers from Xcode."),
                    .init(symbol: "arrow.triangle.branch", title: "Finished worktrees", text: "Copies agents worked in, once everything in them is on GitHub."),
                    .init(symbol: "terminal", title: "Programs left running", text: "Started by an agent that’s long gone."),
                ])
            }
        }
    }
}

private struct TickAll: View {
    @Environment(AppModel.self) private var model
    var items: [CleanupItem]
    var body: some View {
        let ids = Set(items.filter { $0.blocked == nil }.map(\.id)), all = ids.isSubset(of: model.selected)
        if ids.count > 1 {
            Button(all ? "Untick all" : "Tick all") { withAnimation(Theme.quick) { if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) } } }
                .buttonStyle(QuietButton())
        }
    }
}

private struct NoteRow: View {
    var note: SpaceNote
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: note.path)]) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title).fontWeight(.medium)
                    Text(note.why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(Format.bytes(note.bytes)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                Image(systemName: "arrow.up.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).frame(width: 10).accessibilityHidden(true)
            }
            .rowPadding()
        }
        .buttonStyle(RowButton())
        .help("Show in Finder")
        .accessibilityHint("Shows it in Finder")
    }
}

/// Same ink as the button and the bar it adds up to. The whole start of the row ticks it, so it's easy to hit.
private struct InkCheckbox: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            let box = RoundedRectangle(cornerRadius: 5)
            box.fill(.primary.opacity(configuration.isOn ? 1 : 0.04))
                .overlay { box.strokeBorder(.primary.opacity(configuration.isOn ? 0 : enabled ? 0.32 : 0.14), lineWidth: 1) }
                .overlay {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(scheme == .dark ? .black : .white)
                        .opacity(configuration.isOn ? 1 : 0).scaleEffect(configuration.isOn ? 1 : 0.6)
                }
                .frame(width: 17, height: 17)
                .animation(.easeOut(duration: 0.12), value: configuration.isOn)
                .padding(.leading, Theme.inset).padding(.trailing, 9)
                .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

struct CleanupRow: View {
    @Environment(AppModel.self) private var model
    var item: CleanupItem
    @Binding var opened: String?

    private var isOpen: Bool { opened == item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .leading) {
                // Only the box ticks. A click anywhere else explains, so looking closer never picks something by accident.
                Button { withAnimation(Theme.quick) { opened = isOpen ? nil : item.id } } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).fontWeight(.medium).lineLimit(1)
                            Text(item.answer).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Text(size).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        Chevron(isOpen: isOpen)
                    }
                    .padding(.leading, 28)
                    .rowPadding()
                }
                .buttonStyle(RowButton()).probe("row:\(item.id)")
                .accessibilityHint(isOpen ? "Hides the details" : "Shows what goes, what stays and how it comes back")
                Toggle(isOn: Binding(get: { model.selected.contains(item.id) && item.blocked == nil },
                                     set: { if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) } })) {
                    Text("\(item.title), \(size)")
                }
                .toggleStyle(InkCheckbox())
                .probe("tick:\(item.id)")
                .disabled(item.blocked != nil)
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 14) {
                    FactList(facts: item.facts).probe("facts:\(item.id)")
                    if let place = item.location(home: NSHomeDirectory()) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: place)]) }.buttonBorderShape(.capsule)
                    }
                }
                .padding(.leading, 28 + Theme.inset).padding(.trailing, Theme.inset).padding(.top, 2).padding(.bottom, 16)
                .transition(.opacity)
            }
        }
    }

    private var size: String {
        if item.action == .prunePnpm { return "Size unknown" }
        return item.usesMemory ? "\(Format.memory(item.bytes)) memory" : Format.bytes(item.bytes)
    }
}
