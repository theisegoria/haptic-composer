import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct ReviewTravelView: View {
    static let windowID = "trigger-sweep-review"
    @State private var choosing = false
    @State private var issue: String?
    @State private var source: URL?
    @State private var report: DeviceReview.TravelReport?
    @State private var selected = 0

    var body: some View {
        Group {
            if let report, report.sweeps.indices.contains(selected) {
                VStack(alignment:.leading,spacing:14) {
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
                    SweepDetails(sweep:report.sweeps[selected])
                }.padding(20)
            } else if report != nil {
                ContentUnavailableView("No trigger sweeps",systemImage:"waveform.slash",
                                       description:Text("This review has no recorded trigger travel."))
            } else if source != nil {
                ProgressView("Checking review files…")
            } else {
                ContentUnavailableView {
                    Label("Trigger Sweep Review",systemImage:"chart.xyaxis.line")
                } description: {
                    Text("Inspect a Haptic Preview review without changing your history or connecting a controller.")
                } actions: {
                    Button("Choose Review…") { choosing = true }
                }
            }
        }
        .frame(minWidth:760,minHeight:505)
        .toolbar {
            Button("Choose Review…",systemImage:"folder") { choosing = true }
                .disabled(source != nil)
        }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[UTType(importedAs:DeviceReview.format)]) { result in
            switch result {
            case .success(let url): source = url
            case .failure(let error): issue = error.localizedDescription
            }
        }
        .task(id:source) {
            guard let url = source else { return }
            defer { source = nil }
            do {
                let loaded = try await Self.load(url)
                try Task.checkCancellation()
                selected = 0
                report = loaded
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        .alert("Couldn’t read review",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    @concurrent private static func load(_ url:URL) async throws -> DeviceReview.TravelReport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try DeviceReview.inspect(url)
    }
}

private struct SweepDetails: View {
    let sweep: DeviceReview.TravelSweep
    var body: some View {
        HStack {
            Text(verbatim:sweep.controllerModel)
            Text(sweep.side == "left" ? "Left trigger" : "Right trigger")
            Spacer()
            LabeledContent("Gain") { Text(sweep.triggerGain,format:.percent) }.fixedSize()
            Divider().frame(height:16)
            LabeledContent("Zones sampled") { Text(verbatim:"\(sweep.coveredZones) / 10") }.fixedSize()
            Divider().frame(height:16)
            LabeledContent("Longest gap (s)") {
                Text(sweep.longestGapSeconds,format:.number.precision(.fractionLength(3)))
            }.fixedSize()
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
