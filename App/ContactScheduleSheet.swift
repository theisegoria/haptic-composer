import StudioKit
import SwiftUI

struct ContactScheduleSheet: View {
    let sequence: ContactSequence
    let apply: (ContactSequence) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var budget = "10"
    @State private var blockFrames = 32
    @State private var schedule: ContactSchedule?
    @State private var issue: String?

    private struct Request: Equatable {
        let milliseconds: Int
        let blockFrames: Int
    }
    private var request: Request? {
        guard let value = Int(budget), (0...60_000).contains(value) else { return nil }
        return Request(milliseconds: value, blockFrames: blockFrames)
    }
    private var current: ContactSchedule? {
        guard let request, let schedule, schedule.report.blockFrames == request.blockFrames,
              schedule.report.allowedDelayFrames == request.milliseconds * (ContactSequence.rate / 1000) else { return nil }
        return schedule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Plan Contact Starts", systemImage: "clock.badge.checkmark").font(.title2.bold())
                Spacer()
                Text("Max delay (ms)").accessibilityHidden(true)
                TextField("Max delay (ms)", text: $budget)
                    .labelsHidden().frame(width: 72).textFieldStyle(.roundedBorder)
                Picker("Frames per callback", selection: $blockFrames) {
                    ForEach([1, 16, 32, 64, 128, 256, 480, 1024, 4096], id: \.self) { frames in
                        Text(frames, format: .number).tag(frames)
                    }
                }.fixedSize()
            }
            Text("Preview the earliest available starts in playback order. Muted contacts also use a voice.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if let report = current?.report {
                headline(report)
                comparison(report)
                if let change = report.difference {
                    HStack {
                        Text("Scope frames changed").foregroundStyle(.secondary)
                        number(change.changedScopeFrames)
                        Divider().frame(height: 12)
                        Text("Drive values changed").foregroundStyle(.secondary)
                        number(change.changedDriveValues)
                        Divider().frame(height: 12)
                        Text("Largest step").foregroundStyle(.secondary)
                        number(change.maximumDriveDelta)
                    }.font(.callout).monospacedDigit().accessibilityElement(children: .combine)
                }
                if let frame = report.moves.compactMap(\.crossedReleaseFrame).first {
                    HStack {
                        Label("Fixed state releases at frame", systemImage: "exclamationmark.triangle")
                        Text(frame, format: .number)
                        Divider().frame(height: 12)
                        Text("Contacts moving past release")
                        Text(report.releaseCrossings, format: .number).bold()
                    }.font(.callout).monospacedDigit().accessibilityElement(children: .combine)
                }
                if report.moves.isEmpty {
                    ContentUnavailableView("The current starts already fit.", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    moves(report)
                }
            } else if request == nil {
                message("Enter a whole number from 0 to 60,000 ms.")
            } else if let issue {
                Text(issue).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Checking contact lifetimes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Durations and contact settings stay fixed. The mix and finish time can change. Preloading a callback can still start events early.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("Use Plan changes the draft. Apply Sequence updates the project.")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Plan") {
                    guard let proposal = current?.proposal, current?.report.status == .ready else { return }
                    apply(proposal)
                    dismiss()
                }.buttonStyle(.borderedProminent)
                    .disabled(current?.report.status != .ready)
            }
        }
        .padding(22)
        .frame(width: 825, height: 540)
        .task(id: request) {
            schedule = nil
            issue = nil
            guard let request else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await Self.evaluate(sequence, request)
                try Task.checkCancellation()
                schedule = result
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    @concurrent private static func evaluate(_ sequence: ContactSequence, _ request: Request) async throws -> ContactSchedule {
        try ContactSchedule(sequence, maximumDelayMS: request.milliseconds, blockFrames: request.blockFrames)
    }

    private func message(_ label: LocalizedStringKey) -> some View {
        Label(label, systemImage: "exclamationmark.triangle")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func headline(_ report: ContactSchedule.Report) -> some View {
        HStack(spacing: 9) {
            Group {
                switch report.status {
                case .ready: Label("Fits the budget", systemImage: "checkmark.circle")
                case .unchanged: Label("No changes needed", systemImage: "checkmark.circle")
                case .delayLimit: Label("Delay limit exceeded", systemImage: "exclamationmark.triangle")
                case .timelineLimit: Label("Ends after 60 seconds", systemImage: "exclamationmark.triangle")
                }
            }.font(.headline)
            if let index = report.firstBlockedIndex {
                Text(verbatim: "[\(index)]").monospacedDigit()
            }
            Spacer()
            Text("Required delay (frames)").foregroundStyle(.secondary)
            Text(report.requiredDelayFrames, format: .number).monospacedDigit()
            Divider().frame(height: 12)
            Text(verbatim: String(format: "%.3f ms", report.requiredMilliseconds)).monospacedDigit()
            if report.status == .delayLimit {
                Button("Set Required Limit") {
                    budget = String(Int(report.requiredMilliseconds.rounded(.up)))
                }.help("Update the preview limit without changing the draft.")
            }
        }
    }

    private func comparison(_ report: ContactSchedule.Report) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Timeline")
                Text("Frames")
                Text("Peak queue depth")
                Text("Extra drains")
                Text("Voice steals")
                Text("Preload rejected")
                Text("Preload early")
            }.foregroundStyle(.secondary)
            metrics("Current", report.before)
            metrics("Proposed", report.after)
        }.font(.callout).monospacedDigit()
    }

    private func metrics(_ label: LocalizedStringKey, _ m: ContactSchedule.Metrics?) -> some View {
        GridRow {
            Text(label).gridColumnAlignment(.leading)
            number(m?.frames)
            number(m?.queuePeak)
            number(m?.extraDrains)
            number(m?.voiceSteals)
            number(m?.preloadedRejections)
            number(m?.earlyUpdates)
        }.accessibilityElement(children: .combine)
    }

    private func number(_ value: Int?) -> some View {
        Text(verbatim: value?.formatted() ?? "—")
    }

    private func moves(_ report: ContactSchedule.Report) -> some View {
        Table(report.moves) {
            TableColumn("Event") { row in Text(verbatim: "[\(row.index)]") }.width(50)
            TableColumn("Contact type") { row in Text(row.kind.title) }.width(min: 76, ideal: 92)
            TableColumn("Original frame") { row in number(row.originalFrame) }
            TableColumn("Planned frame") { row in number(row.startFrame) }
            TableColumn("Delay (frames)") { row in number(row.delayFrames) }
            TableColumn("Delay (ms)") { row in
                Text(verbatim: String(format: "%.3f", row.delayMilliseconds))
            }
            TableColumn("Constraint") { row in
                HStack {
                    switch row.reason {
                    case .voiceLimit: Text("Active voices")
                    case .callbackLimit: Text("Callback queue")
                    case .preserveOrder: Text("Contact order")
                    }
                    if row.crossedReleaseFrame != nil {
                        Image(systemName: "exclamationmark.triangle").accessibilityLabel("After fixed release")
                    }
                }
            }.width(min: 120, ideal: 140)
        }.monospacedDigit()
    }
}
