import SwiftUI

/// Who has this Mac. Click it or drag it across. The knob is glass while it moves, and solid when it rests.
struct ShiftSwitch: View {
    var on: Bool
    var busy = false
    var height: CGFloat = 72
    var change: (Bool) -> Void

    @State private var drag: CGFloat?
    /// Off its track: held, or on its way to the other side.
    @State private var lifted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let inset = height * 0.085, knob = (g.size.width - inset * 2) / 2
            let x = inset + (drag ?? (on ? 1 : 0)) * knob
            ZStack(alignment: .leading) {
                Tape(lit: on)
                labels(under: true)
                // Real black under the glass, because macOS takes a tint away when the window isn't in front.
                Capsule().fill(.black.opacity(on ? lifted ? 0.55 : 1 : 0))
                    .frame(width: knob, height: g.size.height - inset * 2)
                    .overlay { Color.clear.glassEffect(on || lifted ? .clear : .regular, in: .capsule) }
                    .scaleEffect(lifted ? CGSize(width: 1.03, height: 1.1) : CGSize(width: 1, height: 1))
                    .shadow(color: .black.opacity(on ? 0.22 : 0.16), radius: lifted ? 12 : 5, y: lifted ? 5 : 2)
                    .offset(x: x)
                    .allowsHitTesting(false)
                // The words change color exactly where the knob covers them.
                labels(under: false)
                    .mask(alignment: .leading) { Capsule().frame(width: knob, height: g.size.height - inset * 2).offset(x: x) }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { v in
                        guard !busy else { return }
                        if drag == nil { withAnimation(.snappy(duration: 0.2)) { lifted = true } }
                        drag = min(1, max(0, (on ? 1 : 0) + v.translation.width / knob))
                    }
                    .onEnded { v in
                        guard drag != nil else { return }
                        let target = (on ? 1 : 0) + v.predictedEndTranslation.width / knob > 0.5
                        withAnimation(spring) { drag = nil }
                        if target == on || busy { land() }
                        choose(target)
                    }
            )
            .animation(spring, value: on)
        }
        .frame(height: height)
        .anchorPreference(key: VestOrigin.self, value: .unitPoint(UnitPoint(x: 0.75, y: 0.5))) { $0 }
        // Also when an agent flips it.
        .onChange(of: on) { land(after: 0.32) }
        .sensoryFeedback(.alignment, trigger: on)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Who has this Mac")
    }

    private var spring: Animation { reduceMotion ? .linear(duration: 0.01) : .spring(duration: 0.42, bounce: 0.16) }

    private func choose(_ agents: Bool) {
        guard agents != on, !busy else { return }
        if !reduceMotion { withAnimation(.snappy(duration: 0.15)) { lifted = true } }
        change(agents)
    }

    private func land(after seconds: Double = 0) {
        withAnimation(.smooth(duration: 0.3).delay(seconds)) { lifted = false }
    }

    private func labels(under: Bool) -> some View {
        HStack(spacing: 0) {
            label("You", agents: false, under: under)
            label("Agents", agents: true, under: under)
        }
    }

    @ViewBuilder private func label(_ text: String, agents: Bool, under: Bool) -> some View {
        let word = Text(text)
            .font(.system(size: height * 0.27, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        if under {
            Button { choose(agents) } label: { word.foregroundStyle(.primary.opacity(on == agents && !lifted ? 0 : 0.62)).contentShape(.capsule) }
                .buttonStyle(.plain)
                .probe(agents ? "switch:agents" : "switch:you")
                .accessibilityAddTraits(on == agents ? .isSelected : [])
        } else {
            word.foregroundStyle(on ? AnyShapeStyle(Theme.vest) : AnyShapeStyle(.primary))
        }
    }
}

/// The reflective strip of a work vest: dull grey until light hits it. A shift lights it up, and so does your pointer.
struct Tape: View {
    var lit: Bool
    @State private var pointer: CGPoint?
    @State private var sweep: CGFloat = -0.4
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            ZStack {
                Rectangle().fill(.primary.opacity(lit ? 0 : scheme == .dark ? 0.10 : 0.07))
                LinearGradient(stops: Self.silver, startPoint: .topLeading, endPoint: .bottomTrailing).opacity(lit ? 1 : 0)
                Weave().stroke(lit ? .black.opacity(0.10) : .primary.opacity(0.055), lineWidth: 0.75)
                Weave().stroke(lit ? .white : .primary.opacity(0.5), lineWidth: 0.75)
                    .mask { RadialGradient(colors: [.black, .clear], center: at(pointer, in: g.size), startRadius: 0, endRadius: g.size.height * 1.5) }
                    .opacity(pointer == nil ? 0 : 1)
                LinearGradient(colors: [.clear, .white.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.35)
                    .rotationEffect(.degrees(18)).scaleEffect(y: 2.4)
                    .position(x: g.size.width * sweep, y: g.size.height / 2)
                    .opacity(lit ? 1 : 0)
            }
            .clipShape(.capsule)
            .overlay { Capsule().strokeBorder(.black.opacity(lit ? 0.14 : 0.06), lineWidth: 0.5) }
        }
        .animation(.easeOut(duration: 0.35), value: lit)
        .onContinuousHover { phase in
            withAnimation(.easeOut(duration: 0.18)) { if case .active(let p) = phase { pointer = p } else { pointer = nil } }
        }
        .onChange(of: lit) {
            sweep = -0.4
            if lit, !reduceMotion { withAnimation(.easeInOut(duration: 1.1).delay(0.25)) { sweep = 1.4 } }
        }
        .accessibilityHidden(true)
    }

    private func at(_ p: CGPoint?, in size: CGSize) -> UnitPoint { p.map { UnitPoint(x: $0.x / max(1, size.width), y: $0.y / max(1, size.height)) } ?? .center }

    private static let silver: [Gradient.Stop] = [(0.93, 0), (0.80, 0.22), (0.98, 0.42), (0.84, 0.6), (0.95, 0.8), (0.82, 1)].map { .init(color: Color(white: $0.0), location: $0.1) }

    /// The small diamonds real tape is made of.
    private struct Weave: Shape {
        func path(in r: CGRect) -> Path {
            var path = Path()
            let gap = max(5, r.height / 9)
            for x in stride(from: -r.height, through: r.width + r.height, by: gap) {
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x + r.height, y: r.height))
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x - r.height, y: r.height))
            }
            return path
        }
    }
}
