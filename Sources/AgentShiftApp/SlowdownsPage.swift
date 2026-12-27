import AgentShiftCore
import SwiftUI

struct SlowdownsHero: View {
    @Environment(AppModel.self) private var model

    var body: some View { Statement(title: title, detail: detail) }

    private var title: String {
        guard let report = model.slowdowns else { return model.isReadingHistory ? "Reading" : "What slows agents down" }
        return model.hasSlowdowns ? "\(Format.spoken(report.waiting)) of waiting" : "Nothing to go on yet"
    }
    private var detail: String {
        guard let report = model.slowdowns else { return "Going through the last \(Slowdowns.days) days of agent history. It stays on this Mac." }
        guard model.hasSlowdowns else { return "AgentShift reads what Claude Code and Codex remember. Come back after agents have worked here." }
        return "In the last \(report.days) days, agents waited \(report.share)% of their time.\nThe rest was thinking and writing."
    }
}

struct SlowdownsBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ActionBar {
            if model.isReadingHistory {
                FloatingProgress(text: "Reading agent history…")
            } else {
                Button("Check again") { Task { await model.readHistory() } }.buttonStyle(FloatingButton())
                if model.hasSlowdowns {
                    CopyButton(title: "Copy a request for an agent", text: SlowdownReport.request).buttonStyle(FloatingButton(isMain: true))
                        .help("Paste it into a thread in T3 Code").probe("copy:all")
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.isReadingHistory)
    }
}

struct SlowdownsPage: View {
    @Environment(AppModel.self) private var model
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let report = model.slowdowns, model.hasSlowdowns {
                let findings = report.findings(takesTurns: model.preferences.takeTurns)
                if !findings.isEmpty { PageSection("Worth fixing") { Panel { ForEach(findings) { FindingRow(finding: $0) } } } }
                PageSection("What they waited for") { Panel { WaitChart(report: report) } }
                if !report.steps.isEmpty {
                    PageSection("Slowest steps", footer: "Agents often run several steps at once, so these times are estimates. Time you took to approve something isn’t counted.") {
                        Text("Click one to copy a request for an agent")
                    } content: {
                        Panel {
                            ForEach(report.steps.prefix(showsAll ? 40 : 8)) { StepRow(step: $0, request: report.request(for: $0)) }
                            if report.steps.count > 8 {
                                Button { withAnimation(Theme.quick) { showsAll.toggle() } } label: {
                                    Text(showsAll ? "Show fewer" : "Show \(min(report.steps.count, 40) - 8) more").foregroundStyle(.secondary).rowPadding(10)
                                }
                                .buttonStyle(RowButton())
                            }
                        }
                    }
                }
            } else if model.slowdowns == nil {
                WaitingRows(count: 5)
            }
        }
        .task {
            // Opening the page again soon doesn't need another look.
            if model.slowdowns.map({ Date().timeIntervalSince($0.madeAt) > 600 }) ?? true { await model.readHistory() }
        }
    }
}

struct FindingRow: View {
    @Environment(AppModel.self) private var model
    var finding: SlowdownFinding

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(finding.title).fontWeight(.medium)
                Text(finding.detail).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if finding.turnsOnTurns {
                Button("Take turns") { withAnimation(Theme.quick) { model.preferences.takeTurns = true } }.buttonBorderShape(.capsule)
                    .help("Agents then run builds, typechecks and tests a few at a time")
            } else if let request = finding.request {
                CopyButton(title: "Copy request", text: request).buttonBorderShape(.capsule).help("Paste it into a thread in T3 Code").probe("copy:\(finding.id)")
            }
        }
        .rowPadding(13)
    }
}

/// One measure, so one color. The numbers are written out, so nothing depends on comparing lengths.
struct WaitChart: View {
    var report: SlowdownReport
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let main = report.mainWaits, longest = max(main.shown.first?.seconds ?? 1, main.rest)
        VStack(spacing: 12) {
            ForEach(main.shown) { bar($0.kind.title, $0.seconds, of: longest) }
            if main.rest >= 60 { bar("Everything else", main.rest, of: longest) }
        }
        .rowPadding(15)
        .onAppear { withAnimation(reduceMotion ? nil : .smooth(duration: 0.6)) { grown = true } }
    }

    private func bar(_ title: String, _ seconds: Double, of longest: Double) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(Format.brief(seconds)).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { g in
                UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3)
                    .fill(.primary.opacity(0.72))
                    .frame(width: max(2, g.size.width * (grown ? seconds / longest : 0)))
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(Format.spoken(seconds))
        .help("\(Int((seconds / report.waiting * 100).rounded()))% of the waiting")
    }
}

struct StepRow: View {
    var step: SlowdownReport.Step
    var request: String
    @Environment(AppModel.self) private var model
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        Button {
            model.copy(request)
            copied = true
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.name).lineLimit(1).truncationMode(.head)
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                Text(copied ? "Copied" : hovering ? "Copy request" : Format.brief(step.seconds)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            .rowPadding(10)
        }
        .buttonStyle(RowButton()).probe("step:\(step.name)")
        .onHover { hovering = $0 }
        .task(id: copied) { if copied, (try? await Task.sleep(for: .seconds(2))) != nil { copied = false } }
        .accessibilityLabel("\(step.name), \(Format.spoken(step.seconds)). \(detail)")
        .accessibilityHint("Copies a request for an agent to make it faster")
    }

    private var detail: String {
        "\(step.project.isEmpty ? "" : "\(step.project), ")\(step.runs.formatted()) \(step.runs == 1 ? "run" : "runs"), usually \(Format.brief(step.usual))"
    }
}
