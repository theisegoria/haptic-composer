import SwiftUI
import StudioKit

struct DirectionTable: View {
    let report: DeviceReview.DirectionReport

    var body: some View {
        HStack(spacing:20) {
            LabeledContent("Zones with both directions") { Text(verbatim:"\(report.pairedZones) / 10") }
            LabeledContent("Gaps over 100 ms") { Text(report.gaps,format:.number) }
            LabeledContent("Repeated times") { Text(report.duplicateTimes,format:.number) }
        }
        .font(.callout).monospacedDigit().fixedSize()
        Table(report.zones) {
            TableColumn("Zone") { Text($0.id,format:.number) }.width(42)
            TableColumn("Pulls") { Text($0.pull.samples,format:.number) }.width(48)
            TableColumn("Pull mean") { offset($0.pull.meanDifference) }
            TableColumn("Releases") { Text($0.release.samples,format:.number) }.width(65)
            TableColumn("Release mean") { offset($0.release.meanDifference) }
            TableColumn("Pull − release") { offset($0.pullMinusRelease) }
            TableColumn("Held") { Text($0.hold.samples,format:.number) }.width(46)
            TableColumn("Unknown") { Text($0.unknown.samples,format:.number) }.width(69)
        }.monospacedDigit()
        Text("Counts are samples. Each mean is finger minus arm travel. Pull minus release needs both directions in that zone. A dash means missing data.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Text("The first sample, repeated times and gaps over 100 ms have unknown direction. Unchanged finger positions count as held.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Text("Travel differences do not measure force or device latency.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func offset(_ x: Double?) -> some View {
        if let x { Text(x,format:.number.precision(.fractionLength(3)).sign(strategy:.always(includingZero:false))) }
        else { Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("No samples") }
    }
}

struct PressComparisonTable: View {
    let sweep: DeviceReview.TravelSweep
    let predicted: DeviceReview.PressComparison

    var body: some View {
        HStack {
            Label("Predicted right trigger",systemImage:"slider.horizontal.3")
            Text(verbatim:predicted.material)
            Text(verbatim:"\(predicted.current.fullResistanceN.formatted()) N")
            Spacer()
            switch predicted.current.match(sweep) {
            case .matches: Label("Clip hash matches",systemImage:"equal.circle")
            case .differs: Label("Clip hash differs",systemImage:"exclamationmark.triangle")
            case .unavailable: Label("Clip hash unavailable",systemImage:"questionmark.circle")
            }
        }.font(.callout).monospacedDigit()
        Table(sweep.zones) {
            TableColumn("Zone") { Text($0.id,format:.number) }.width(44)
            TableColumn("Sweep design") { zone in
                Text(zone.requestedResistance,format:.percent.precision(.fractionLength(1)))
            }
            TableColumn("Current project") { zone in
                strength(predicted.current.strengths[zone.id])
            }
            TableColumn("With preference") { zone in
                if let proposed = predicted.proposed { strength(proposed.strengths[zone.id]) }
                else { Text(verbatim:"—").accessibilityLabel("No applicable preference") }
            }
            TableColumn("Change") { zone in
                if let proposed = predicted.proposed {
                    let delta = proposed.strengths[zone.id] - predicted.current.strengths[zone.id]
                    Text(delta,format:.number.sign(strategy:.always(includingZero:false)))
                        .fontWeight(delta == 0 ? .regular : .bold)
                } else { Text(verbatim:"—").accessibilityLabel("No applicable preference") }
            }.width(68)
        }.monospacedDigit()
        if let changes = predicted.changedZones {
            LabeledContent("Zones changed by the saved material preference") {
                Text(verbatim:"\(changes.count) / 10")
            }.fixedSize()
        } else if predicted.sessionMode == nil {
            Text("Choose a completed session to preview a saved material preference.")
        } else {
            Text("See Saved preferences for the material comparison.")
        }
        Text("Sweep design is the original request. Project columns predict static strengths before gain on a 1–8 scale. The hash compares clip bytes only.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Text("This sheet uses the project as it was when opened. Reopen after editing. Nothing is applied or sent to a controller.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }

    private func strength(_ value: Int) -> some View {
        HStack {
            ProgressView(value:Double(value),total:8).accessibilityHidden(true)
            Text(value,format:.number)
        }
    }
}

struct SavedPreferences: View {
    let predicted: DeviceReview.PressComparison
    let name: String

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(verbatim:name).font(.headline).lineLimit(1)
                Spacer()
                Text(predicted.sessionMode == .rehearsal ? "Rehearsal" : "Operator report")
                    .foregroundStyle(.secondary)
            }
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:14) {
                GridRow {
                    Text("Setting")
                    Text("Current project")
                    Text("Saved")
                    Text("Unit")
                    Text("Status")
                }.font(.headline)
                Divider()
                ForEach(predicted.preferences ?? [],id:\.axis) { row in
                    GridRow {
                        Text(LocalizedStringKey(row.axis.label))
                        value(row.current)
                        value(row.chosen)
                        Text(LocalizedStringKey(row.unit))
                        if let reason = row.blockedReason {
                            Text(LocalizedStringKey(reason)).foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        } else {
                            Label("Available",systemImage:"checkmark.circle")
                        }
                    }
                }
            }.monospacedDigit()
            Divider()
            Text("These choices come from the saved session, independently of the sweep. Only material resistance affects the predicted trigger strengths.")
            Text("To apply available settings, open Paired Calibration and review this session. Rehearsal and approximate trials cannot select a preference.")
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    @ViewBuilder private func value(_ x: Double?) -> some View {
        if let x { Text(x,format:.number.precision(.significantDigits(1...6))) }
        else { Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("Unavailable") }
    }
}
