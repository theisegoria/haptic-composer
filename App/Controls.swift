import SwiftUI
import StudioKit

struct Controls: View {
    @Binding var project: Project
    let space: ComposerSpace
    let material: String?
    let rule: String?
    let eventMaterials: RuleMaterials.EventIndex
    let session: Engine.Session?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.inspector) {
                switch space {
                case .materials: materialFields
                case .rules: ruleFields
                case .bench: benchFields
                case .mechanisms:
                    Toggle("Material press", isOn: Binding(get: { project.bench.press != nil }, set: { enabled in
                        var bench = project.bench
                        bench.press = enabled ? PressAction(material: bench.b) : nil
                        project.bench = bench
                    }))
                    if let action = Binding($project.bench.press) {
                        PressSettings(action: action, materials: project.bench.materials)
                    } else {
                        heading("Dial feedback")
                        Text("Adjust the ten zone strengths. Compile rounds each value to an integer from 1 to 8.")
                            .font(.callout).foregroundStyle(.secondary)
                        ParameterRow(label: "Detent strength", value: Binding(get: { project["detent"] }, set: {
                            project["detent"] = $0.rounded()
                            project.bench.zones = nil
                        }), range: 1...8)
                        Button("Reset Curve") { project.bench.zones = nil }
                    }
                }
                Divider()
                Button("Reset Controls") {
                    var p = project
                    p.values = Project().values
                    p.bench.width = 1
                    if space == .mechanisms { p.bench.press = nil; p.bench.zones = nil }
                    if space == .bench { p.bench.states = nil }
                    project = p
                }
                if project.input != nil { Button("Use Sample") { project = Project() } }
            }.padding(Theme.Spacing.inspector)
        }
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        HStack {
            Text(text).font(.caption.bold()).textCase(.uppercase).foregroundStyle(.secondary)
            Divider().frame(height: 1)
            Spacer()
        }.overlay(alignment: .bottom) { Divider().offset(y: 4) }
    }

    @ViewBuilder private var materialFields: some View {
        if let i = project.bench.materials.firstIndex(where: { $0.id == material }) {
            let item = $project.bench.materials[i]
            heading("Material")
            TextField("Name", text: item.name)
            ParameterRow(label: "Stiffness", value: item.stiffness, range: 0.01...1)
            ParameterRow(label: "Loss", value: item.loss, range: 0...1)
            ParameterRow(label: "Density", value: item.density, range: 1...30000, unit: "kg/m³")
            ParameterRow(label: "Grain", value: item.grainMM, range: 0.1...100, unit: "mm")
            heading("Elastic response")
            ParameterRow(label: "Young’s modulus", value: item.modulusGPa, range: 0.001...1000, unit: "GPa")
            ParameterRow(label: "Poisson’s ratio", value: item.poisson, range: 0...0.499)
            ParameterRow(label: "Restitution", value: item.restitution, range: 0...1)
        } else { Text("Select a material to edit its properties.") }
    }

    @ViewBuilder private var ruleFields: some View {
        if let i = project.bench.rules.firstIndex(where: { $0.id == rule }) {
            let item = $project.bench.rules[i]
            let materials = RuleMaterials(project, events: eventMaterials)
            heading("Condition")
            Picker("Event", selection: item.kind) {
                ForEach(["impact","slide","roll","fracture","detent"],id:\.self) { Text(LocalizedStringKey($0.capitalized)).tag($0) }
            }
            Picker("Material B", selection: item.material) {
                Text("Any").tag(String?.none)
                ForEach(materials.ids, id: \.self) { id in
                    materials[id].label.tag(Optional(id))
                }
                if case let .unavailable(id) = materials[item.wrappedValue.material] {
                    materials[id].label.tag(Optional(id)).disabled(true)
                }
            }
            LabeledContent("Tag") {
                TextField("Any tag", text: Binding(get: { item.wrappedValue.tag ?? "" },
                                                   set: { item.wrappedValue.tag = ContactRule.tag(from: $0) }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
            }
            Text("A tagged rule applies only to events with the same tag.").font(.caption).foregroundStyle(.secondary)
            heading("Recipe")
            ParameterRow(label: "Gain", value: item.gain, range: 0...2)
            ParameterRow(label: "Carrier scale", value: item.pitch, range: 0.2...3)
            ParameterRow(label: "Damping", value: item.damping, range: 0.2...3)
            route
            Button("Remove Rule") { project.bench.rules.remove(at: i) }
        } else { Text("Select a rule to edit its condition and recipe.") }
    }

    private var route: some View {
        VStack(spacing: 10) {
            heading("Route")
            Picker("Route", selection: .constant(0)) {
                Text("Events").tag(0)
                Text("Audio").tag(1).disabled(true)
                Text("Both").tag(2).disabled(true)
            }.pickerStyle(.segmented).labelsHidden().disabled(true)
            Text("Audio routes need a separate audio engine.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var benchFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(project.bench.kind == "impact" ? "Recipe · Impact" : "Recipe · Slide")
            LabeledContent("Carrier", value: String(localized:"From stiffness"))
            LabeledContent("Decay", value: String(localized:"From loss"))
            parameter("gamma","Exponent γ")
            if project.bench.singleEvent {
                LabeledContent("Event tag") {
                    TextField("No tag", text: Binding(get: { project.bench.eventTag ?? "" },
                                                      set: { project.bench.eventTag = ContactRule.tag(from: $0) }))
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                }
            }
            LabeledContent("2nd partial", value: "½ f, 40%")
            route
            heading("Placement")
            parameter("pan", "Pan")
            ParameterRow(label: "Width", value: $project.bench.width, range: 0...1)
            heading("Mix")
            LabeledContent("Bus", value: NSLocalizedString(project.bench.kind.capitalized,comment:"Bus"))
            LabeledContent("Voices", value: "16")
            parameter("gain","Master gain")
            Toggle("Continuous states", isOn: Binding(get: { project.bench.states != nil }, set: { enabled in
                project.bench.states = enabled ? StateMix() : nil
            }))
            if let mix = Binding($project.bench.states) { StateControls(mix: mix) }
            DisclosureGroup("Synthesis") {
                parameter("stiffness","Stiffness scale")
                parameter("damping","Damping scale")
            }
            #if HC_ENABLE_CTACTILE
            ControllerPanel(project: project)
            #endif
        }.font(.callout)
    }

    private func parameter(_ key: String, _ label: LocalizedStringKey) -> some View {
        let range = Engine.controls.first { $0.key == key }!.range
        return ParameterRow(label: label, value: Binding(get: { project[key] }, set: { project[key] = $0 }), range: range, pan: key == "pan")
    }
}

struct ParameterRow: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""
    var pan = false
    private var formatted: String {
        if pan {
            if abs(value) < 0.005 { return String(localized:"Center") }
            return String(format: "%@ %.0f%%", value < 0 ? String(localized:"L") : String(localized:"R"), abs(value)*100)
        }
        return value.formatted(.number.precision(.fractionLength(0...3))) + (unit.isEmpty ? "" : " " + unit)
    }
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(formatted).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range) { Text(label) }
                .controlSize(.small).labelsHidden().accessibilityValue(formatted)
        }.font(.callout)
    }
}

struct MaterialList: View {
    let project: Project
    @Binding var selected: String?
    var body: some View {
        Table(project.bench.materials, selection: $selected) {
            TableColumn("Material") { Text(verbatim:$0.displayName) }.width(min: 100, ideal: 130)
            TableColumn("Stiffness") { Text($0.stiffness, format: .number.precision(.fractionLength(2))) }
            TableColumn("Loss") { Text($0.loss, format: .number.precision(.fractionLength(2))) }
            TableColumn("kg/m³") { Text($0.density, format: .number.precision(.fractionLength(0))) }
            TableColumn("Hz") { Text($0.nominalHz, format: .number.precision(.fractionLength(1))).foregroundStyle(.secondary) }
            TableColumn("Decay ms") { Text($0.decayMS, format: .number.precision(.fractionLength(1))).foregroundStyle(.secondary) }
        }.monospacedDigit()
    }
}

struct RuleList: View {
    let project: Project
    let eventMaterials: RuleMaterials.EventIndex
    @Binding var selected: String?
    var body: some View {
        let materials = RuleMaterials(project, events: eventMaterials)
        List(selection: $selected) {
            Section("Most specific first") {
                ForEach(project.bench.orderedRules) { rule in
                    HStack(spacing: 14) {
                        Label(LocalizedStringKey(rule.kind.capitalized), systemImage: "waveform").font(.headline)
                        VStack(alignment: .leading) {
                            materials[rule.material].label
                            if let tag = rule.tag {
                                Label { Text(verbatim: tag) } icon: { Image(systemName: "tag") }
                                    .font(.caption).accessibilityLabel(Text("Tag")).accessibilityValue(Text(verbatim: tag))
                            }
                            Text(String(format: NSLocalizedString("Gain %.2f · Carrier ×%.2f · Damping ×%.2f",comment:"Rule summary"),rule.gain,rule.pitch,rule.damping))
                                .foregroundStyle(.secondary).font(.caption).monospacedDigit()
                        }
                        Spacer()
                        Text("Events").font(.caption)
                    }.padding(.vertical,7).tag(rule.id)
                }
            }
        }
    }
}

private extension RuleMaterials.Target {
    var label: Text {
        switch self {
        case .any: Text("Any material")
        case .preset(let preset): Text(verbatim: preset.displayName)
        case .event(let id): Text("\(id) · Event file")
        case .unavailable(let id): Text("\(id) · Unavailable")
        }
    }
}

extension SurfacePreset {
    /// Preserve user edits and imported names. Translate only unchanged built-in examples.
    var displayName: String {
        let originals = ["steel":"Metal plate","wood":"Hardwood","rubber":"Rubber","stone":"Stone","ceramic":"Ceramic"]
        return originals[id] == name ? NSLocalizedString(name,comment:"Built-in material") : name
    }
}
