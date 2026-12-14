import SwiftUI
import StudioKit

struct StateControls: View {
    @Binding var mix: StateMix
    var body: some View {
        Group {
            ParameterRow(label: "State gain", value: $mix.gain, range: 0...1)
            ParameterRow(label: "Duration", value: $mix.duration, range: 0.1...60, unit: "s")
            DisclosureGroup("Heartbeat") {
                ParameterRow(label: "Rate", value: $mix.bpm, range: 30...220, unit: "bpm")
                ParameterRow(label: "Strength", value: $mix.heartbeat, range: 0...1)
                ParameterRow(label: "Irregularity", value: $mix.irregularity, range: 0...0.25)
                ParameterRow(label: "Primary carrier", value: $mix.carrierHz, range: StateMix.carrierRange, unit: "Hz")
                ParameterRow(label: "Pulse gap", value: $mix.gapFraction, range: StateMix.gapRange, unit: "beats")
                LabeledContent("At this rate") {
                    Text(verbatim: (60_000 * mix.gapFraction / mix.bpm).formatted(.number.precision(.fractionLength(1))) + " ms")
                        .monospacedDigit()
                }
                Button("Reset Pulse Shape") {
                    var updated = mix
                    updated.carrierHz = StateMix.defaultCarrierHz
                    updated.gapFraction = StateMix.defaultGap
                    mix = updated
                }.controlSize(.small)
                    .disabled(mix.carrierHz == StateMix.defaultCarrierHz && mix.gapFraction == StateMix.defaultGap)
            }
            DisclosureGroup("Breathing") {
                ParameterRow(label: "Rate", value: $mix.breaths, range: 4...60, unit: "/min")
                ParameterRow(label: "Depth", value: $mix.depth, range: 0...1)
            }
            DisclosureGroup("Proximity") {
                ParameterRow(label: "Closeness", value: $mix.closeness, range: 0...1)
                ParameterRow(label: "Bearing", value: $mix.bearing, range: -1...1, pan: true)
                Toggle("Custom curve", isOn: Binding(get: { mix.proximityCurve != nil }, set: { enabled in
                    mix.proximityCurve = enabled ? ProximityCurve() : nil
                }))
                if let curve = Binding($mix.proximityCurve) {
                    ProximityCurveEditor(curve: curve, closeness: mix.closeness)
                } else {
                    Text("Fixed mapping: 0.5 to 6 pulses per second, strength equal to closeness.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup("Impact ducking") {
                ParameterRow(label: "Reduction", value: $mix.duckDB, range: 0...30, unit: "dB")
                ParameterRow(label: "Hold time", value: $mix.duckMS, range: 0...1000, unit: "ms")
            }
            Text("Use Sampled Library to keep continuous states. Device feel is uncalibrated.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Five points per table at fixed closeness. Each slider stays between its neighbours.
struct ProximityCurveEditor: View {
    @Binding var curve: ProximityCurve
    let closeness: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("At current closeness") {
                Text(String(format: NSLocalizedString("%.2f pulses/s · strength %.2f", comment: "Proximity curve readout"),
                            curve.rate(at: closeness), curve.strength(at: closeness))).monospacedDigit()
            }
            table("Pulses per second", values: curve.rateHz, range: ProximityCurve.rateRange) { curve.setRate($0, at: $1) }
            table("Pulse strength", values: curve.strength, range: 0...1) { curve.setStrength($0, at: $1) }
            Button("Reset Curve") { curve = ProximityCurve() }.controlSize(.small)
            Text("Points sit at 0, 25, 50, 75 and 100% closeness. Values never decrease. Device feel is uncalibrated.")
                .font(.caption).foregroundStyle(.secondary)
        }.font(.callout)
    }

    private func table(_ title: LocalizedStringKey, values: [Double], range: ClosedRange<Double>,
                       set: @escaping (Double, Int) -> Void) -> some View {
        DisclosureGroup(title) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                let percent = index * 100 / (ProximityCurve.points - 1)
                let shown = value.formatted(.number.precision(.fractionLength(0...3)))
                HStack {
                    Text(verbatim: "\(percent)%").monospacedDigit().frame(width: 42, alignment: .leading)
                    Slider(value: Binding(get: { value }, set: { set($0, index) }), in: range) { Text(title) }
                        .controlSize(.small).labelsHidden()
                        .accessibilityLabel(Text(title))
                        .accessibilityValue(Text(verbatim: "\(percent)%, \(shown)"))
                    Text(verbatim: shown).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
        }
    }
}
