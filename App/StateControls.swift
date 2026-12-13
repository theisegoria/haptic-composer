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
            }
            DisclosureGroup("Breathing") {
                ParameterRow(label: "Rate", value: $mix.breaths, range: 4...60, unit: "/min")
                ParameterRow(label: "Depth", value: $mix.depth, range: 0...1)
            }
            DisclosureGroup("Proximity") {
                ParameterRow(label: "Closeness", value: $mix.closeness, range: 0...1)
                ParameterRow(label: "Bearing", value: $mix.bearing, range: -1...1, pan: true)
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
