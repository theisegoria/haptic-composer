import StudioKit
import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct ReviewTravelView: View {
    static let windowID = "trigger-sweep-review"
    private enum Page { case travel, directions, project, preferences }
    private enum Request: Equatable { case review(URL), session(URL), copy }
    @Environment(\.dismiss) private var dismiss
    @State private var project: Project?
    @State private var page = Page.travel
    @State private var choosing = false
    @State private var choosingSession = false
    @State private var sessionName: String?
    @State private var issue: String?
    @State private var request: Request?
    @State private var report: DeviceReview.TravelReport?
    @State private var selected = 0

    // Pin the project at presentation. An edit in another window must not change
    // the comparison after loading a session. Reopen for a fresh snapshot.
    init(project: Project? = nil) {
        _project = State(initialValue:project)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if let report, report.sweeps.indices.contains(selected) {
                let sweep = report.sweeps[selected]
                HStack {
                    Picker("Sweep",selection:$selected) {
                        ForEach(report.sweeps.indices,id:\.self) { index in
                            Text(verbatim:"\(index + 1). \(report.sweeps[index].clipName)").tag(index)
                        }
                    }
                    Spacer()
                    Text(verbatim:"\(report.phoneModel) · iOS \(report.systemVersion)")
                        .foregroundStyle(.secondary)
                }
                Picker("Review",selection:$page) {
                    Text("Recorded travel").tag(Page.travel)
                    Text("Pull & release").tag(Page.directions)
                    if report.predicted != nil { Text("Predicted strengths").tag(Page.project) }
                    if sessionName != nil { Text("Saved preferences").tag(Page.preferences) }
                }.pickerStyle(.segmented).labelsHidden()
                if page == .directions || page == .project {
                    HStack(spacing:16) {
                        Text(verbatim:sweep.controllerModel).lineLimit(1)
                        Text(sweep.side == "left" ? "Left trigger" : "Right trigger")
                        LabeledContent("Gain") { Text(sweep.triggerGain,format:.percent) }.fixedSize()
                    }.font(.callout).foregroundStyle(.secondary)
                }
                switch page {
                case .travel: SweepDetails(sweep:sweep)
                case .directions:
                    if let direction = sweep.directional { DirectionTable(report:direction) }
                case .project:
                    if let predicted = report.predicted { PressComparisonTable(sweep:sweep,predicted:predicted) }
                case .preferences:
                    if let predicted = report.predicted, let sessionName {
                        SavedPreferences(predicted:predicted,name:sessionName)
                    }
                }
            } else if report != nil {
                ContentUnavailableView("No trigger sweeps",systemImage:"waveform.slash",
                                       description:Text("This review has no recorded trigger travel."))
            } else if request != nil {
                ProgressView("Checking review files…")
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ContentUnavailableView {
                    Label("Trigger Sweep Review",systemImage:"chart.xyaxis.line")
                } description: {
                    Text("Inspect a Haptic Preview review without changing your history or connecting a controller.")
                } actions: {
                    Button("Choose Review…") { chooseReview() }
                }
            }
            if project != nil || report != nil {
                Divider()
                HStack {
                    if request != nil { ProgressView().controlSize(.small) }
                    if report != nil {
                        Button("Choose Review…",systemImage:"folder") { chooseReview() }
                        if report?.predicted != nil {
                            Button("Choose Session…") { choosingSession = true; choosing = true }
                        }
                        Button("Copy Report JSON",systemImage:"doc.on.doc") { request = .copy }
                            .help("Copies every sweep, clip metadata and phone description.")
                    }
                    Spacer()
                    if project != nil { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
                }.disabled(request != nil)
            }
        }
        .padding(20)
        .frame(minWidth:760,minHeight:505)
        .fileImporter(isPresented:$choosing,allowedContentTypes:choosingSession ? [.folder] : [UTType(importedAs:DeviceReview.format)]) { result in
            switch result {
            case .success(let url): request = choosingSession ? .session(url) : .review(url)
            case .failure(let error): issue = error.localizedDescription
            }
        }
        .task(id:request) {
            guard let pending = request else { return }
            defer { request = nil }
            do {
                switch pending {
                case .review(let url):
                    let loaded = try await Self.load(url,project:project)
                    try Task.checkCancellation()
                    selected = 0
                    sessionName = nil
                    page = project == nil ? .travel : .directions
                    report = loaded
                case .session(let url):
                    guard let project else { return }
                    let comparison = try await Self.compare(url,project:project)
                    try Task.checkCancellation()
                    report?.predicted = comparison
                    sessionName = url.lastPathComponent
                    page = .preferences
                case .copy:
                    guard let report else { return }
                    let json = try await Self.json(report)
                    try Task.checkCancellation()
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setString(json,forType:.string) else {
                        throw StudioError(String(localized:"Could not copy the report."))
                    }
                }
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .alert("Couldn’t read review",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private func chooseReview() {
        choosingSession = false
        choosing = true
    }

    @concurrent private static func load(_ url:URL,project:Project?) async throws -> DeviceReview.TravelReport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result = try DeviceReview.inspect(url,directions:true)
        if let project, !result.sweeps.isEmpty {
            result.predicted = try DeviceReview.comparePress(project)
        }
        return result
    }

    @concurrent private static func compare(_ url:URL,project:Project) async throws -> DeviceReview.PressComparison {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try DeviceReview.comparePress(project,session:url)
    }

    @concurrent private static func json(_ report:DeviceReview.TravelReport) async throws -> String {
        try report.json()
    }
}

private struct SweepDetails: View {
    let sweep: DeviceReview.TravelSweep

    private var controller: some View {
        HStack {
            Text(verbatim:sweep.controllerModel)
            Text(sweep.side == "left" ? "Left trigger" : "Right trigger")
        }
    }

    private var measurements: some View {
        HStack {
            LabeledContent("Gain") { Text(sweep.triggerGain,format:.percent) }.fixedSize()
            Divider().frame(height:16)
            LabeledContent("Zones sampled") { Text(verbatim:"\(sweep.coveredZones) / 10") }.fixedSize()
            Divider().frame(height:16)
            LabeledContent("Duration (s)") {
                Text(sweep.spanSeconds,format:.number.precision(.fractionLength(3)))
            }.fixedSize()
            Divider().frame(height:16)
            LabeledContent("Longest gap (s)") {
                Text(sweep.longestGapSeconds,format:.number.precision(.fractionLength(3)))
            }.fixedSize()
        }
    }

    var body: some View {
        ViewThatFits(in:.horizontal) {
            HStack {
                controller
                Spacer()
                measurements
            }
            VStack(alignment:.leading) {
                controller
                measurements
            }
        }.font(.callout).monospacedDigit()
        Table(sweep.zones) {
            TableColumn("Zone") { zone in Text(zone.id,format:.number) }.width(50)
            TableColumn("Design") { zone in
                HStack {
                    ProgressView(value:zone.requestedResistance)
                        .accessibilityHidden(true)
                    Text(zone.requestedResistance,format:.percent.precision(.fractionLength(0)))
                }
            }.width(min:100,ideal:125)
            TableColumn("Samples") { zone in Text(zone.samples,format:.number) }.width(min:65,ideal:80)
            TableColumn("Mean finger") { zone in travel(zone.meanFinger) }
            TableColumn("Mean arm") { zone in travel(zone.meanArm) }
            TableColumn("Mean difference") { zone in travel(zone.meanDifference) }
            TableColumn("Peak difference") { zone in travel(zone.peakAbsoluteDifference) }
        }
        .monospacedDigit()
        Text("Design shows requested resistance before gain. Travel uses a 0–1 scale. Mean difference is finger minus arm, and peak difference is absolute. A dash means no samples.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Text("Travel differences do not measure force or device latency.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func travel(_ value: Double?) -> some View {
        if let value {
            Text(value,format:.number.precision(.fractionLength(3)))
        } else {
            Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("No samples")
        }
    }
}
