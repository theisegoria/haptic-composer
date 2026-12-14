import SwiftUI
import StudioKit
import UniformTypeIdentifiers

/// Only an explicit selection can change the document. Device transport is
/// outside this sheet, including in a build with the optional controller SDK.
struct CalibrationSheet: View {
    let project: Project
    let onApply: (Project, Project) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var material: String
    @State private var mode = CalibrationPlan.Mode.rehearsal
    @State private var model = ""
    @State private var seed = UInt32.random(in:0...UInt32.max)
    @State private var repetitions = 4
    @State private var session: CalibrationSession?
    @State private var feltBoth = false
    @State private var failure: String?
    @State private var saved: URL?
    @State private var working = false
    @State private var selection = Set<CalibrationPlan.Axis>()

    init(project: Project, onApply: @escaping (Project, Project) throws -> Void) {
        self.project = project
        self.onApply = onApply
        _material = State(initialValue:project.bench.press?.material ?? project.bench.b)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Paired Calibration",systemImage:"slider.horizontal.3").font(.title2.bold())
            Text("Compare two alternatives at a time. This sheet writes local files and never starts a controller.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            Group {
                if let session {
                    details(session)
                    if session.isComplete { summary(session) }
                    else { trial(session) }
                } else { setup }
            }.disabled(working)
            if let failure {
                Label(LocalizedStringKey(failure),systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            Divider()
            HStack {
                if working { ProgressView().controlSize(.small) }
                if let session {
                    Button("Show Session in Finder") { NSWorkspace.shared.open(session.folder) }
                } else {
                    Button("Resume Session…",action:resume)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if session == nil {
                    Button("Create Session…",action:create).buttonStyle(.borderedProminent)
                        .disabled(mode == .operatorReported && model.trimmingCharacters(in:.whitespaces).isEmpty)
                } else if let session, session.isComplete, session.plan.mode == .operatorReported {
                    Button("Apply to Project") { apply(session) }
                        .buttonStyle(.borderedProminent).disabled(selection.isEmpty)
                }
            }.disabled(working)
        }.padding(24).frame(width:540).interactiveDismissDisabled(working)
    }

    private var setup: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("Mode",selection:$mode) {
                Text("Offline rehearsal").tag(CalibrationPlan.Mode.rehearsal)
                Text("Operator report").tag(CalibrationPlan.Mode.operatorReported)
            }.pickerStyle(.segmented)
            if mode == .operatorReported {
                TextField("Controller model",text:$model)
                Text("Use one controller throughout. Record a vote only after personally trying both files with a compatible host.")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
            } else {
                Text("Practice answers stay separate. Rehearsal never recommends a setting.")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            Picker("Press material",selection:$material) {
                ForEach(project.bench.materials) { item in Text(verbatim:item.displayName).tag(item.id) }
            }
            Picker("Pairs per comparison",selection:$repetitions) {
                ForEach([2,4,6,8],id:\.self) { n in Text(verbatim:String(n)).tag(n) }
            }
            HStack {
                Text("Order seed")
                TextField("Order seed",value:$seed,format:.number.grouping(.never)).labelsHidden().frame(width:130)
                Spacer()
                Text("Total pairs")
                Text(verbatim:String(repetitions*4)).monospacedDigit()
            }
            Text("Compares material resistance, yield click, heartbeat carrier and pulse gap. Each setting appears first equally often.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    private func details(_ run: CalibrationSession) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(LocalizedStringKey(run.plan.mode == .rehearsal ? "Offline rehearsal" : "Operator report")).bold()
                if let model = run.plan.controllerModel { Text(verbatim:model).lineLimit(1) }
                Spacer()
                Text(run.plan.createdAt,style:.date)
            }
            HStack {
                Text(verbatim:run.plan.material.displayName).lineLimit(1)
                ProgressView(value:Double(run.completed),total:Double(run.count))
                Text(verbatim:"\(run.completed) / \(run.count)").monospacedDigit()
            }
        }
    }

    @ViewBuilder private func trial(_ run: CalibrationSession) -> some View {
        if let axis = run.nextAxis {
            GroupBox {
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text(LocalizedStringKey(axis.label)).font(.headline)
                        Spacer()
                        Text("Trial")
                        Text(verbatim:String(run.completed+1)).monospacedDigit()
                    }
                    if run.prepared {
                        Text(LocalizedStringKey(axis == .materialForce ?
                            "Use the two right-trigger profiles with the same host settings." :
                            "Use the signed 8-bit stereo files at 3 kHz with the same host settings. Route only to haptic actuators."))
                            .fixedSize(horizontal:false,vertical:true)
                        Button("Show A and B in Finder",systemImage:"folder") { NSWorkspace.shared.open(run.pairFolder) }
                        if run.plan.mode == .operatorReported {
                            Toggle("I personally tried both alternatives on this controller.",isOn:$feltBoth)
                        } else {
                            Text("Practice only. No preference will be saved.").foregroundStyle(.secondary)
                        }
                        HStack {
                            Group {
                                Button("Choose A") { answer(run,.a) }
                                Button("Choose B") { answer(run,.b) }
                                Button("No preference") { answer(run,.tie) }
                            }.disabled(run.plan.mode == .operatorReported && !feltBoth)
                            Spacer()
                            Button("Skip") { answer(run,.skip) }
                        }
                        Button("Record Answer from iPhone…",systemImage:"iphone") { importAnswer(run) }
                            .help("Reads the answer file Haptic Preview wrote for this pair and checks it against the pair.")
                    } else {
                        Text("Prepare a pair to compare A first, then B. Responses are saved as you go.")
                            .fixedSize(horizontal:false,vertical:true)
                        Button("Prepare A and B",systemImage:"folder.badge.plus") {
                            update { try run.preparePair() }
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding(8)
            }
        }
    }

    private func summary(_ run: CalibrationSession) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(LocalizedStringKey(run.plan.mode == .rehearsal ?
                "Rehearsal complete. No settings were selected." :
                "Operator preferences only. The controller and physical response were not verified."))
                .font(.headline).fixedSize(horizontal:false,vertical:true)
            if run.plan.mode == .operatorReported {
                if let rows = try? run.adjustments(for: project) {
                    PreferenceList(rows: rows, selection: $selection)
                } else {
                    Text("Cannot evaluate preferences for this project.").foregroundStyle(.secondary)
                }
            }
            if let saved {
                Button("Show Report in Finder",systemImage:"folder") { NSWorkspace.shared.open(saved) }
            } else {
                Button("Export Results…",systemImage:"square.and.arrow.up") {
                    guard let url = destination("Results") else { return }
                    update(report:url) { try run.exportResults(to:url); return run }
                }
            }
        }
    }

    private func apply(_ run: CalibrationSession) {
        guard !working, !selection.isEmpty else { return }
        let original = project
        let axes = selection
        failure = nil
        working = true
        Task {
            defer { working = false }
            do {
                let next = try await Task.detached(priority: .userInitiated) {
                    try run.applying(axes, to: original)
                }.value
                try onApply(original, next)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }

    private func destination(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func create() {
        do {
            let plan = try CalibrationPlan(project:project,material:material,mode:mode,
                                         model:mode == .operatorReported ? model:nil,seed:seed,repetitions:repetitions)
            guard let url = destination("Calibration") else { return }
            update { try CalibrationSession.create(plan,at:url) }
        } catch { failure = error.localizedDescription }
    }

    private func resume() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { try CalibrationSession(opening:url) }
    }

    private func answer(_ run: CalibrationSession, _ choice: CalibrationSession.Choice) {
        let confirmation = choice == .skip ? false : feltBoth
        update { try run.record(trial:run.completed+1,choice:choice,feltBoth:confirmation) }
    }

    private func importAnswer(_ run: CalibrationSession) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = String(localized:"Choose the answer file Haptic Preview wrote for this pair.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { try run.record(answerFile:url) }
    }

    private func update(report: URL? = nil, _ work: @escaping @Sendable () throws -> CalibrationSession) {
        guard !working else { return }
        failure = nil
        working = true
        Task {
            defer { working = false }
            do {
                session = try await Task.detached(priority:.userInitiated,operation:work).value
                feltBoth = false
                saved = report
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct PreferenceList: View {
    let rows: [CalibrationSession.Adjustment]
    @Binding var selection: Set<CalibrationPlan.Axis>

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Choose which settings to change. Each pair tested one setting in isolation.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(rows, id: \.axis) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Toggle(isOn: Binding(get: { selection.contains(row.axis) }, set: { enabled in
                            if enabled { selection.insert(row.axis) } else { selection.remove(row.axis) }
                        })) { Text(LocalizedStringKey(row.axis.label)) }
                        .disabled(row.blockedReason != nil)
                        Spacer()
                        if let chosen = row.chosen {
                            if let current = row.current {
                                Text(current, format: .number.precision(.significantDigits(1...5)))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").accessibilityLabel("Changes to")
                            }
                            Text(chosen, format: .number.precision(.significantDigits(1...5)))
                            Text(LocalizedStringKey(row.unit))
                        }
                    }.monospacedDigit()
                    if let reason = row.blockedReason {
                        Text(LocalizedStringKey(reason)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Only the selected values enter the project. You can undo them together.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
