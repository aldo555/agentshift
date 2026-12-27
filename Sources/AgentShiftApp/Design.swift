import AgentShiftCore
import SwiftUI

enum Theme {
    /// The yellow of a work vest. Only ever means one thing: agents have this Mac.
    static let vest = Color(.displayP3, red: 0.89, green: 0.96, blue: 0.10)
    /// Where text starts. Panels reach a little further out, so their text lines up with the headings.
    static let margin: CGFloat = 30
    static let inset: CGFloat = 14
    static let width: CGFloat = 720
    static let quick = Animation.smooth(duration: 0.25)
}

extension Font {
    /// Wide letters, like the lettering on workwear. For statements about this Mac only.
    static func sign(_ size: CGFloat) -> Font { .system(size: size, weight: .bold).width(.expanded) }
}

// MARK: The top of a page

/// Where the yellow comes from: the Agents side of the switch.
struct VestOrigin: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) { value = value ?? nextValue() }
}

/// One statement and one control. Turns vest yellow during a shift.
struct Hero<Content: View>: View {
    var on: Bool
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, on ? .light : scheme)
            .backgroundPreferenceValue(VestOrigin.self) { anchor in
                GeometryReader { g in VestFill(on: on, origin: anchor.map { g[$0] } ?? CGPoint(x: g.size.width / 2, y: 0)) }
            }
    }
}

/// Spreads out from the switch when a shift starts, and back when it ends.
private struct VestFill: View {
    var on: Bool
    var origin: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reaches under the toolbar, and further for when someone pulls the page down.
    private static let above: CGFloat = 460

    var body: some View {
        GeometryReader { g in
            let reach = hypot(g.size.width, g.size.height + Self.above) * 2
            if reduceMotion {
                Theme.vest.opacity(on ? 1 : 0).animation(.easeOut(duration: 0.2), value: on)
                    .padding(.top, -Self.above)
            } else {
                Circle().fill(Theme.vest)
                    .frame(width: reach, height: reach)
                    .scaleEffect(on ? 1 : 0.0001)
                    .position(origin)
                    .animation(.smooth(duration: on ? 0.7 : 0.45), value: on)
            }
        }
        .clipShape(Above(by: Self.above))
        .contentShape(.rect)
        .gesture(WindowDragGesture())
        .accessibilityHidden(true)
    }

    private struct Above: Shape {
        var by: CGFloat
        func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY - by, width: rect.width, height: rect.height + by)) }
    }
}

extension View {
    /// Fades as it slides under the toolbar, so the two never have to be read through each other.
    func fadesUnderToolbar() -> some View {
        visualEffect { content, proxy in
            let hidden = max(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY) / max(1, proxy.size.height * 0.75)
            return content.opacity(1 - min(1, hidden)).blur(radius: 6 * min(1, hidden))
        }
    }
}

struct Statement: View {
    var title: String
    var detail: String
    var size: CGFloat = 40

    var body: some View {
        VStack(spacing: size * 0.2) {
            Text(title)
                .font(.sign(size))
                .tracking(size > 24 ? -0.6 : 0)
                .lineLimit(1).minimumScaleFactor(0.55)
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(size > 24 ? .title3 : .callout)
                .foregroundStyle(.primary.opacity(0.64))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .monospacedDigit()
                .contentTransition(.opacity)
        }
        .frame(maxWidth: 520)
        .fadesUnderToolbar()
    }
}

/// What the shift gave the agents, in numbers that climb while apps close.
struct FreedFigures: View {
    var freed: Freed
    var size: CGFloat
    var body: some View {
        HStack(alignment: .top, spacing: size * 1.5) {
            if freed.memory > 0 || freed.processor == nil { figure(freed.memory == 0 ? "0 MB" : Format.memory(freed.memory), "memory freed") }
            if let share = freed.processor { figure("\(share)%", "processor freed").transition(.opacity) }
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.4), value: freed)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.sign(size)).monospacedDigit().contentTransition(.numericText())
            Text(label).font(size > 20 ? .callout : .caption).foregroundStyle(.primary.opacity(0.64))
        }
        .fixedSize()
    }
}

// MARK: Glass

/// The buttons that float above a page. Everything they float over is solid, so the glass has something to bend.
struct FloatingButton: ButtonStyle {
    var isMain = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    /// macOS takes the color out of glass in a window that isn't in front, and ink on grey is hard to read.
    @Environment(\.appearsActive) private var isInFront

    func makeBody(configuration: Configuration) -> some View {
        let ink = scheme == .dark ? Color(white: 0.96) : Color(white: 0.09), filled = isMain && enabled && isInFront
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, isMain ? 22 : 18).frame(height: 42)
            .foregroundStyle(filled ? AnyShapeStyle(scheme == .dark ? .black : .white) : enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .contentShape(.capsule)
            .glassEffect(filled ? .regular.tint(ink).interactive() : .regular.interactive(enabled), in: .capsule)
    }
}

/// Holds a page's main action at the bottom of the window, so it's there however far down you are.
struct ActionBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        GlassEffectContainer(spacing: 12) { HStack(spacing: 10) { content } }
            .padding(.horizontal, Theme.margin).padding(.top, 10).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
    }
}

/// What a long job is doing, in the place of the button that started it.
struct FloatingProgress: View {
    var text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle).contentTransition(.opacity)
        }
        .padding(.leading, 16).padding(.trailing, 20).frame(height: 42)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Panels and rows

/// Rows on one quiet surface, with a line between them.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider().opacity(0.6).padding(.horizontal, Theme.inset) }
                    row
                }
            }
        }
        .background(.primary.opacity(scheme == .dark ? 0.05 : 0.035))
        .clipShape(.rect(cornerRadius: 18))
        .padding(.horizontal, -Theme.inset)
    }
}

extension View {
    func rowPadding(_ vertical: CGFloat = 12) -> some View {
        padding(.horizontal, Theme.inset).padding(.vertical, vertical).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PageSection<Content: View, Trailing: View>: View {
    var title: String
    var note: String?
    var footer: String?
    var trailing: Trailing
    var content: Content

    init(_ title: String, note: String? = nil, footer: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title; self.note = note; self.footer = footer; self.trailing = trailing(); self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    trailing.font(.callout).foregroundStyle(.secondary)
                }
                if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            content
            if let footer { Text(footer).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// A word you can click, quiet until the pointer is on it.
struct QuietButton: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering ? .primary : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect.inset(by: -6))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A whole row you can click.
struct RowButton: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(.primary.opacity(configuration.isPressed ? 0.09 : hovering ? 0.045 : 0))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct Chevron: View {
    var isOpen: Bool
    var body: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10).accessibilityHidden(true)
    }
}

/// "14 already fine": opens to show the rows it stands for.
struct Folded<Content: View>: View {
    var title: String
    var id: String
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    var body: some View {
        Panel {
            Button { withAnimation(Theme.quick) { isOpen.toggle() } } label: {
                HStack { Text(title); Spacer(); Chevron(isOpen: isOpen) }.rowPadding()
            }
            .buttonStyle(RowButton()).probe(id)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen { content }
        }
    }
}

/// Short answers with the question in front, always in the same order, so they're quick to scan.
struct FactList: View {
    var facts: [Fact]
    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            ForEach(facts) { fact in
                GridRow {
                    Text(fact.label).foregroundStyle(.secondary).fixedSize()
                    Text(fact.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.callout)
    }
}

/// Holds the place of rows that are on their way, so nothing jumps when they arrive.
struct WaitingRows: View {
    var count = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion { rows.opacity(0.7) } else { rows.phaseAnimator([0.45, 0.9]) { rows, light in rows.opacity(light) } animation: { _ in .easeInOut(duration: 0.9) } }
    }

    private var rows: some View {
        Panel {
            ForEach(0..<count, id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(repeating: "m", count: [16, 12, 18, 14, 11][i % 5])).fontWeight(.medium)
                    Text(String(repeating: "m", count: [30, 34, 27, 32, 29][i % 5])).font(.callout)
                }
                .redacted(reason: .placeholder)
                .rowPadding()
            }
        }
        .accessibilityHidden(true)
    }
}

/// For a page with nothing in it yet: what will be here, in the order it happens.
struct Preview: View {
    struct Item { var symbol: String; var title: String; var text: String }
    var items: [Item]
    var body: some View {
        Panel {
            ForEach(items, id: \.title) { item in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Image(systemName: item.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).fontWeight(.medium)
                        Text(item.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .rowPadding()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Says that it worked, so nobody presses it twice.
struct CopyButton: View {
    @Environment(AppModel.self) private var model
    var title: String
    var text: String
    @State private var copied = false

    var body: some View {
        Button { model.copy(text); copied = true } label: {
            // Both words take up room, so the button keeps its size.
            ZStack { Text(title).opacity(copied ? 0 : 1); Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0) }
                .animation(.easeOut(duration: 0.15), value: copied)
        }
        .accessibilityLabel(copied ? "Copied" : title)
        .task(id: copied) { if copied, (try? await Task.sleep(for: .seconds(2))) != nil { copied = false } }
    }
}

extension View {
    /// Lets the click test find this view. Does nothing in the real app.
    @ViewBuilder func probe(_ id: String) -> some View {
        #if DEBUG
        modifier(Probe(id: id))
        #else
        self
        #endif
    }
}

#if DEBUG
/// Tells the click test where a view is. Only in the test's own window, because the real one shows the same views elsewhere.
private struct Probe: ViewModifier {
    let id: String
    @Environment(\.isClickTest) private var isClickTest
    func body(content: Content) -> some View {
        if isClickTest {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Renderer.frames[id] = $0 }.onDisappear { Renderer.frames[id] = nil }
        } else {
            content
        }
    }
}
extension EnvironmentValues { @Entry var isClickTest = false }
#endif
