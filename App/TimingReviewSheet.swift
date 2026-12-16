import AppKit
import SwiftUI
import StudioKit

struct TimingReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project
    @State private var blockFrames = 32
    @State private var report: TimingReview?
    @State private var issue: String?
    @State private var copyRequested = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("Event Timing", systemImage: "waveform.path.ecg").font(.title2.bold())
                Spacer()
                Picker("Frames per callback", selection: $blockFrames) {
                    ForEach([1, 16, 32, 64, 128, 256, 480, 1024, 4096], id: \.self) { size in
                        Text(size, format: .number).tag(size)
                    }
                }.fixedSize().disabled(copyRequested)
            }
            Text("Offline simulation at 3,000 Hz. No controller input or output.")
                .foregroundStyle(.secondary)
            if let report, report.blockFrames == blockFrames {
                TimingComparison(report: report).id(blockFrames)
            } else if issue == nil {
                ProgressView("Checking event timing…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Spacer(minLength: 0)
            if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            Divider()
            HStack {
                Button("Copy Timing Report", systemImage: "doc.on.doc") { copyRequested = true }
                    .disabled(report?.blockFrames != blockFrames || copyRequested)
                if copied { Label("Copied", systemImage: "checkmark").foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 760, height: 520)
        .task(id: blockFrames) {
            report = nil
            issue = nil
            copied = false
            do {
                let result = try await Self.review(project, frames: blockFrames)
                try Task.checkCancellation()
                report = result
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .task(id: copyRequested) {
            guard copyRequested, let report else { return }
            defer { copyRequested = false }
            do {
                let json = try await Self.json(report)
                try Task.checkCancellation()
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(json, forType: .string) else {
                    throw StudioError(String(localized: "Could not copy the report."))
                }
                copied = true
                issue = nil
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
    }

    @concurrent private static func review(_ project: Project, frames: Int) async throws -> TimingReview {
        try TimingReview(project: project, blockFrames: frames)
    }

    @concurrent private static func json(_ report: TimingReview) async throws -> String {
        try report.json()
    }
}

private struct TimingComparison: View {
    let report: TimingReview

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TimingChart(report: report)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Preloaded callback", systemImage: "tray.full").font(.headline)
                    row("Overloaded blocks", report.overloadedBlocks)
                    row("Rejected contacts", report.rejectedContacts)
                    row("Rejected state changes", report.rejectedStates)
                    row("Early updates", report.earlyUpdates)
                    metric("Largest shift", String(format: "%.2f ms",
                        Double(report.worstEarlyFrames) * 1000 / Double(report.sampleRate)))
                    Text("All updates enter one queue at the start of each block. Only the first 32 fit.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    Label("Exact timeline", systemImage: "timer").font(.headline)
                    row("Updates delivered", report.updates)
                    row("Peak queue depth", report.queuePeak)
                    row("Extra drains", report.intraFrameDrains)
                    row("Voice steals", report.voiceSteals)
                    if report.matchesSingleFrame {
                        Label("Matches single-frame playback", systemImage: "checkmark.circle")
                            .foregroundStyle(.primary)
                    } else {
                        Label("Playback differs by block size", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                    Text("The timeline drains the queue on time. A new contact can replace one of 16 active voices.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Int) -> some View {
        metric(title, value.formatted())
    }

    private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }
}

private struct TimingChart: View {
    let report: TimingReview
    @State private var selected: Int
    private let peak: Int

    init(report: TimingReview) {
        self.report = report
        let busiest = report.busiest
        _selected = State(initialValue: report.preloadedBlocks.firstIndex { $0.id == busiest?.id } ?? 0)
        peak = busiest?.updates ?? 0
    }

    var body: some View {
        if report.preloadedBlocks.indices.contains(selected) {
            let block = report.preloadedBlocks[selected]
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Updates per callback").font(.headline)
                    Spacer()
                    HStack(spacing: 6) {
                        Text("Peak")
                        Text(peak, format: .number).fontWeight(.semibold)
                        Text("Queue capacity · 32").padding(.leading, 9)
                    }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                GeometryReader { bounds in
                    Canvas { context, size in
                        let count = CGFloat(report.renderFrames)
                        let scale = (size.height - 12) / CGFloat(max(4, peak))
                        let cap = size.height - scale * CGFloat(report.queueCapacity)
                        var cursor = CGPoint.zero
                        for item in report.preloadedBlocks {
                            let x = size.width * CGFloat(item.startFrame) / count
                            let duration = min(report.blockFrames, report.renderFrames - item.startFrame)
                            let width = max(4, size.width * CGFloat(duration) / count)
                            let height = min(size.height - 3, max(3, CGFloat(item.updates) * scale))
                            let bar = CGRect(x: min(x, size.width - width), y: size.height - height,
                                             width: width, height: height)
                            context.fill(Path(bar), with: .color(item.rejected > 0 ? .orange : .studio))
                            if item.id == block.id {
                                cursor = CGPoint(x: min(size.width - 3, max(3, bar.midX)), y: bar.minY)
                            }
                        }
                        if cap >= 0 {
                            var line = Path()
                            line.move(to: CGPoint(x: 0, y: cap))
                            line.addLine(to: CGPoint(x: size.width, y: cap))
                            context.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                        context.fill(Path(ellipseIn: CGRect(x: cursor.x - 3, y: cursor.y - 3, width: 6, height: 6)),
                                     with: .color(.primary))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let frame = location.x / max(1, bounds.size.width) * CGFloat(report.renderFrames)
                        let target = Int(frame) / report.blockFrames * report.blockFrames
                        if let index = report.preloadedBlocks.indices.min(by: {
                            abs(report.preloadedBlocks[$0].startFrame - target) < abs(report.preloadedBlocks[$1].startFrame - target)
                        }) { selected = index }
                    }
                }
                .frame(height: 90)
                .background(.quaternary.opacity(0.45))
                .accessibilityHidden(true)
                HStack {
                    Button("Previous callback", systemImage: "chevron.left") { selected -= 1 }
                        .disabled(selected == 0).labelStyle(.iconOnly)
                    Button("Next callback", systemImage: "chevron.right") { selected += 1 }
                        .disabled(selected == report.preloadedBlocks.count - 1).labelStyle(.iconOnly)
                    Text(String(format: "%.3f s", Double(block.startFrame) / Double(report.sampleRate)))
                    Text("Updates").foregroundStyle(.secondary)
                    Text(block.updates, format: .number)
                    Text("Rejected updates").foregroundStyle(.secondary)
                    Text(block.rejected, format: .number)
                    Spacer()
                    Text("Duration").foregroundStyle(.secondary)
                    Text(String(format: "%.3f s", Double(report.renderFrames) / Double(report.sampleRate)))
                }.font(.callout).monospacedDigit()
            }
        }
    }
}
