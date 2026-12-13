import SwiftUI
import StudioKit

struct PressSettings: View {
    @Binding var action: PressAction
    let materials: [SurfacePreset]

    private func scaled(_ path: WritableKeyPath<PressAction, Double>, by factor: Double) -> Binding<Double> {
        Binding(get: { action[keyPath: path] * factor }, set: { action[keyPath: path] = $0 / factor })
    }

    var body: some View {
        Picker("Material", selection: $action.material) {
            ForEach(materials) { item in Text(verbatim: item.displayName).tag(item.id) }
        }
        ParameterRow(label: "Contact radius", value: scaled(\.indenterRadiusM, by: 1000), range: 0.2...30, unit: "mm")
        ParameterRow(label: "Depth per zone", value: scaled(\.travelToDepthM, by: 1e6), range: 0.1...100, unit: "µm")
        ParameterRow(label: "Full resistance", value: $action.calibrationForceN, range: 1...10000, unit: "N")
        Toggle("Yield threshold", isOn: Binding(get: { action.yieldForceN != nil }, set: { enabled in
            action.yieldForceN = enabled ? action.calibrationForceN / 2 : nil
        }))
        if let force = Binding($action.yieldForceN) {
            ParameterRow(label: "Yield force", value: force, range: 0.1...10000, unit: "N")
            Picker("At yield", selection: $action.onYield) {
                Text("Break").tag(PressAction.Response.break)
                Text("Hold").tag(PressAction.Response.hold)
            }.pickerStyle(.segmented)
        }
        Text("Preview only. No controller reports are sent.").font(.caption).foregroundStyle(.secondary)
    }
}

struct PressEditor: View {
    let action: PressAction
    let materials: [SurfacePreset]
    @State private var position = 0.5

    var body: some View {
        if let zones = try? action.compile(materials), let end = zones.last {
            let force = end.forceN * position * sqrt(position)
            let crossed = force > (action.yieldForceN ?? .infinity)
            VStack(alignment: .leading, spacing: 10) {
                Text("Material press").font(.title2.bold())
                Text("Uncalibrated. Export writes the static curve. The host handles yield and release.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text("Travel")
                    Slider(value: $position, in: 0...1) { Text("Travel") }.labelsHidden()
                    Text(position, format: .percent.precision(.fractionLength(0))).frame(width: 48)
                    Text(force.formatted(.number.precision(.fractionLength(2))) + " N")
                    if crossed {
                        if action.onYield == .break { Text("Break").foregroundStyle(.orange) }
                        else { Text("Hold").foregroundStyle(Theme.accent) }
                    }
                }.monospacedDigit()
                Table(zones) {
                    TableColumn("Zone") { Text(String($0.id)) }.width(42)
                    TableColumn("Depth · µm") { Text($0.depthM * 1e6, format: .number.precision(.fractionLength(1))) }
                    TableColumn("Force · N") { Text($0.forceN, format: .number.precision(.fractionLength(3))) }
                    TableColumn("Strength") { zone in
                        HStack {
                            ProgressView(value: zone.requested, total: 8).accessibilityLabel("Requested strength")
                            Text(String(zone.strength))
                        }
                    }
                    TableColumn("Residual") { Text($0.residual, format: .number.precision(.fractionLength(3))) }
                }.monospacedDigit()
                Text("Residual · compiled minus requested strength").font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        } else {
            ContentUnavailableView("Invalid press settings", systemImage: "exclamationmark.triangle")
        }
    }
}
