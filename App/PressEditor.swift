import SwiftUI
import StudioKit

struct PressSettings: View {
    @Binding var action: PressAction
    let materials: [SurfacePreset]

    private func scaled(_ path: WritableKeyPath<PressAction, Double>, by factor: Double) -> Binding<Double> {
        Binding(get: { action[keyPath: path] * factor }, set: { action[keyPath: path] = $0 / factor })
    }

    private func depth(_ index: Int) -> Binding<Double> {
        Binding(get: { action.depthsM[index]*1e6 }, set: { value in
            guard value.isFinite else { return }
            var depths = action.depthsM
            let low = max(depths[index-1],index == 9 ? 9e-9 : 0)
            let high = index<9 ? depths[index+1]:0.09
            depths[index] = min(high,max(low,value/1e6))
            action.depthTableM = depths
        })
    }

    private func shape(_ quadratic: Bool) {
        let end = action.depthsM[9]
        action.depthTableM = (0..<10).map { i in
            let t = Double(i)/9
            return end*(quadratic ? t*t:t)
        }
    }

    var body: some View {
        Picker("Material", selection: $action.material) {
            ForEach(materials) { item in Text(verbatim: item.displayName).tag(item.id) }
        }
        ParameterRow(label: "Contact radius", value: scaled(\.indenterRadiusM, by: 1000), range: 0.2...30, unit: "mm")
        Toggle("Custom travel",isOn:Binding(get:{ action.depthTableM != nil },set:{ enabled in
            if enabled { action.depthTableM = action.depthsM }
            else { action.depthTableM = nil }
        }))
        if action.depthTableM != nil {
            HStack {
                Button("Even steps") { shape(false) }
                Button("Ease in") { shape(true) }
            }.controlSize(.small)
            Text("Zone depth in µm").font(.caption.bold())
            Grid(alignment:.trailing,horizontalSpacing:10,verticalSpacing:5) {
                ForEach(0..<5,id:\.self) { row in
                    GridRow {
                        ForEach([2*row,2*row+1],id:\.self) { i in
                            HStack(spacing:4) {
                                Text(verbatim:String(i)).foregroundStyle(.secondary)
                                if i == 0 { Text(verbatim:"0").frame(maxWidth:.infinity,alignment:.trailing) }
                                else {
                                    TextField("Zone \(i)",value:depth(i),format:.number.precision(.fractionLength(0...3)))
                                        .labelsHidden().multilineTextAlignment(.trailing)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }
                        }
                    }
                }
            }.monospacedDigit()
            Text("Depth stays between neighbouring zones. Zone zero is always at rest.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        } else {
            ParameterRow(label:"Depth per zone",value:scaled(\.travelToDepthM,by:1e6),
                         range:min(0.1,action.travelToDepthM*1e6)...max(100,action.travelToDepthM*1e6),unit:"µm")
        }
        ParameterRow(label: "Full resistance", value: $action.calibrationForceN,
                     range: min(1,action.calibrationForceN)...max(10000,action.calibrationForceN), unit: "N")
        Toggle("Yield threshold", isOn: Binding(get: { action.yieldForceN != nil }, set: { enabled in
            action.yieldForceN = enabled ? max(0.001,action.calibrationForceN / 2) : nil
        }))
        if let force = Binding($action.yieldForceN) {
            ParameterRow(label: "Yield force", value: force,
                         range: min(0.1,force.wrappedValue)...max(10000,force.wrappedValue), unit: "N")
            Picker("At yield", selection: $action.onYield) {
                Text("Break").tag(PressAction.Response.break)
                Text("Hold").tag(PressAction.Response.hold)
            }.pickerStyle(.segmented)
            if action.onYield == .break {
                ParameterRow(label: "Yield click", value: $action.clickLevel, range: PressAction.clickRange)
                Button("Reset Click Level") { action.clickLevel = PressAction.defaultClick }
                    .controlSize(.small).disabled(action.clickLevel == PressAction.defaultClick)
                Text("Changes the detent in baked yield clips. The resistance test only drives the trigger.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Text("Editing stays offline. Use Test resistance to try the right trigger.").font(.caption).foregroundStyle(.secondary)
    }
}

struct PressEditor: View {
    let document: StudioDocument
    let action: PressAction
    let materials: [SurfacePreset]
    @State private var position = 0.5
    @State private var trace: PressSweep?
    @State private var issue: String?
    @State private var testOpen = false

    var body: some View {
        if let zones = try? action.compile(materials), let end = zones.last {
            let force = end.forceN * action.forceFraction(at:position)
            let crossed = force > (action.yieldForceN ?? .infinity)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Material press").font(.title2.bold())
                    Spacer()
                    Button("Test resistance…",systemImage:"gamecontroller") { testOpen = true }
                        .sheet(isPresented:$testOpen) { TriggerTrialSheet(document:document,action:action,materials:materials) }
                }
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
                HStack {
                    Button("Run offline sweep") {
                        do {
                            trace = try action.sweep(materials)
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }
                    if let trace {
                        Text("Reports").foregroundStyle(.secondary)
                        Text(verbatim:String(trace.reports))
                        Text("Yield clicks").foregroundStyle(.secondary)
                        Text(verbatim:String(trace.clicks))
                        if trace.finalOff { Label("Released",systemImage:"checkmark.circle").foregroundStyle(.green) }
                    }
                }.monospacedDigit().controlSize(.small)
                if let trace {
                    Text(verbatim:trace.events.map { "\($0.milliseconds) ms · \($0.action)" }.joined(separator:"    "))
                        .font(.caption.monospacedDigit()).textSelection(.enabled)
                }
                if let issue { Text(verbatim:issue).foregroundStyle(.orange) }
            }.padding(20)
            .onChange(of:action) { trace = nil; issue = nil }
            .onChange(of:materials) { trace = nil; issue = nil }
        } else {
            ContentUnavailableView("Invalid press settings", systemImage: "exclamationmark.triangle")
        }
    }
}
