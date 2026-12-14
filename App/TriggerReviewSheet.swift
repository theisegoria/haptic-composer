import AppKit
import SwiftUI
import UniformTypeIdentifiers
import StudioKit

struct TriggerReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: Project?
    @State private var source: URL?
    @State private var name = ""
    @State private var reviewID = UUID()
    @State private var selecting = false
    @State private var review: TriggerReview.Report?
    @State private var issue: String?
    @State private var copyRequested = false

    init(project: Project) {
        _snapshot = State(initialValue:project.bench.press == nil ? nil : project)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("Saved Trigger Test",systemImage:"chart.xyaxis.line").font(.title2.bold())
                Spacer()
                Text(verbatim:name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            if let review {
                TrialDetails(report:review).id(reviewID)
            } else if source != nil {
                ProgressView("Reading saved test…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ContentUnavailableView {
                    Label("Review recorded trigger input",systemImage:"doc.text.magnifyingglass")
                } description: {
                    Text("Choose a JSON file saved by Test resistance. Inspect requests and model the recorded changes without connecting a controller.")
                } actions: {
                    Button("Choose Test…") { selecting = true }
                }
            }
            Divider()
            HStack {
                if review != nil {
                    Button("Choose Test…",systemImage:"folder") { selecting = true }
                    Button("Copy Report JSON",systemImage:"doc.on.doc") { copyRequested = true }
                    if source != nil || copyRequested { ProgressView().controlSize(.small) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.disabled(source != nil || copyRequested)
        }
        .padding(22).frame(width:825,height:600)
        .fileImporter(isPresented:$selecting,allowedContentTypes:[.json]) { result in
            do { source = try result.get() } catch { issue = error.localizedDescription }
        }
        .task(id:source) {
            guard let url = source else { return }
            defer { source = nil }
            do {
                let result = try await Self.load(url,project:snapshot)
                try Task.checkCancellation()
                name = url.lastPathComponent
                reviewID = UUID()
                review = result
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .task(id:copyRequested) {
            guard let review, copyRequested else { return }
            defer { copyRequested = false }
            do {
                let json = try await Self.json(review)
                try Task.checkCancellation()
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(json,forType:.string) else {
                    throw StudioError(String(localized:"Could not copy the report."))
                }
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .alert("Saved Trigger Test",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    @concurrent private static func load(_ url: URL, project: Project?) async throws -> TriggerReview.Report {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try TriggerReview.read(url,project:project)
    }

    @concurrent private static func json(_ report: TriggerReview.Report) async throws -> String {
        try report.json()
    }
}

private struct TrialDetails: View {
    let report: TriggerReview.Report
    private enum Page { case recorded, saved, project }
    @State private var page = Page.recorded
    private var prediction: TriggerReview.Prediction? {
        switch page {
        case .recorded: nil
        case .saved: report.modeledOriginal
        case .project: report.modeledProject
        }
    }

    var body: some View {
        let data = report.recorded
        HStack {
            Text(data.ended.displayedReason).font(.headline)
            Spacer()
            Text(verbatim:data.material).foregroundStyle(.secondary)
        }
        HStack(spacing:20) {
            LabeledContent("Duration") { Text(verbatim:"\(data.elapsedMS) ms") }
            LabeledContent("Peak travel") { Text(data.peakTravel,format:.percent) }
            LabeledContent("Gain") { Text(data.gain,format:.percent) }
            LabeledContent("Samples") { Text(data.samples,format:.number) }
        }.monospacedDigit().fixedSize()
        if let timing = data.timing {
            HStack(spacing:22) {
                LabeledContent("Observed") { Text(timing.observed,format:.number) }
                LabeledContent("Superseded") { Text(timing.superseded,format:.number) }
                LabeledContent("Unobserved") { Text(timing.unobserved,format:.number) }
                if let median = timing.medianReadbackMS {
                    LabeledContent("Median readback") { Text(verbatim:"\(median.formatted()) ms") }
                }
            }.font(.callout).monospacedDigit().fixedSize()
            HStack(spacing:18) {
                LabeledContent("Largest service gap") { Text(verbatim:"\(timing.maxServiceGapMS) ms") }
                LabeledContent("Queue peak") { Text(timing.queueHighWater,format:.number) }
                LabeledContent("Press / release") { Text(verbatim:"\(timing.pressed) / \(timing.released)") }
                Spacer()
                reset(timing.resetCheck)
            }.font(.callout).monospacedDigit()
        }
        if let problem = report.replayBlocked {
            Label(LocalizedStringKey(problem.label),systemImage:"exclamationmark.triangle")
                .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        } else {
            Picker("Review",selection:$page) {
                Text("Recorded requests").tag(Page.recorded)
                Text("Model · saved settings").tag(Page.saved)
                if report.modeledProject != nil { Text("Model · current project").tag(Page.project) }
            }.labelsHidden().pickerStyle(.segmented)
        }
        if let prediction {
            HStack(spacing:18) {
                Text(verbatim:prediction.material)
                LabeledContent("Strengths") {
                    Text(verbatim:prediction.strengths.map(String.init).joined(separator:"  "))
                }.fixedSize()
                Spacer()
                LabeledContent("Yield events") { Text(prediction.yields,format:.number) }.fixedSize()
            }.monospacedDigit()
        }
        TrialTimeline(events:prediction?.events ?? data.events)
        if prediction != nil {
            Text("The 1 kHz model holds each position until the next recorded change. Timing can differ from the saved test. Project settings are fixed when this window opens.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        } else {
            Text("Readback is the time to an observed mode change. It cannot establish physical delay or force. A superseded request had no matching change before the next request.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if report.modeledProject == nil && report.replayBlocked == nil {
                Text("Enable Material press and reopen this window to compare the current project.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func reset(_ check: TriggerTrial.ResetCheck) -> some View {
        switch check {
        case .offTransition: Label("Off mode observed",systemImage:"checkmark.circle")
        case .notNeeded: Text("No reset needed")
        case .unconfirmed,.waiting,.disconnected:
            Label("Off mode unconfirmed",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
        }
    }
}

private struct TrialTimeline: View {
    private struct Row: Identifiable {
        let id: Int
        let element: TriggerReview.Step
    }
    private let rows: [Row]
    init(events: [TriggerReview.Step]) {
        rows = events.enumerated().map { Row(id:$0.offset,element:$0.element) }
    }

    var body: some View {
        Table(rows) {
            TableColumn("Time (ms)") { row in Text(row.element.ms,format:.number) }.width(85)
            TableColumn("Event") { row in Text(label(row.element.kind)) }
            TableColumn("Travel") { row in
                Text(row.element.travel,format:.percent.precision(.fractionLength(1)))
            }.width(80)
            TableColumn("Readback") { row in
                if let delay = row.element.observedAfterMS {
                    Text(verbatim:"\(delay) ms")
                } else if let response = row.element.response {
                    Text(response == .superseded ? "Superseded" : "Unobserved")
                } else { Text(verbatim:"—").foregroundStyle(.secondary) }
            }
        }.monospacedDigit()
    }

    private func label(_ kind: TriggerReview.Kind) -> LocalizedStringKey {
        switch kind {
        case .feedbackRequested: "Feedback requested"
        case .feedbackObserved: "Feedback mode observed"
        case .offRequested: "Off requested"
        case .resetRequested: "Stop reset requested"
        case .yield: "Yield"
        }
    }
}
