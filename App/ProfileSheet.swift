import SwiftUI
import StudioKit

struct ProfileSheet: View {
    let project: Project
    let finished: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var omitted = Set<String>()
    @State private var bpm = "60, 90, 140"
    @State private var breathing = "12, 18, 30"
    @State private var proximity = "25, 50, 100"
    @State private var duration: Double?
    @State private var yieldClips = false
    @State private var error: String?
    @State private var job: Task<Void,Never>?
    private var working: Bool { job != nil }

    private var seconds: Binding<Double> {
        Binding(get: { duration ?? project.bench.states?.duration ?? 4 }, set: { duration = $0 })
    }

    private func selection() throws -> ProfileBatch {
        var selection = ProfileBatch(project)
        selection.materials.removeAll { omitted.contains($0) }
        selection.heartbeatBPM = try ProfileBatch.rates(bpm, range: ProfileBatch.heartbeatRange)
        selection.breathsPerMinute = try ProfileBatch.rates(breathing, range: ProfileBatch.breathingRange)
        selection.proximityPercent = try ProfileBatch.rates(proximity, range: ProfileBatch.proximityRange)
        selection.seconds = seconds.wrappedValue
        selection.yieldClips = yieldClips
        return selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bake Profiles").font(.title2.bold())
            Text("Choose static trigger curves and independent state clips. Contact events are excluded.")
                .font(.callout).foregroundStyle(.secondary)
            GroupBox {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum: 180),alignment:.leading)],alignment:.leading,spacing:8) {
                        ForEach(project.bench.materials) { surface in
                            Toggle(isOn:Binding(get: { !omitted.contains(surface.id) }, set: { on in
                                if on { omitted.remove(surface.id) } else { omitted.insert(surface.id) }
                            })) {
                                Text(verbatim:surface.displayName).lineLimit(1)
                            }
                        }
                    }.padding(6)
                }.frame(height:90)
            } label: {
                HStack {
                    Text("Press materials").font(.headline)
                    Spacer()
                    Button("Select All") { omitted.removeAll() }
                    Button("Deselect All") { omitted = Set(project.bench.materials.map(\.id)) }
                }.controlSize(.small)
            }.disabled(working)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Include yield clips", isOn: $yieldClips)
                Text("Adds a finite fracture and click clip for each selected material whose press breaks at its yield force. A host still switches the trigger off.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.disabled(working)
            VStack(alignment: .leading, spacing: 9) {
                Text("Finite state clips").font(.headline)
                Text("Separate whole numbers with commas. Clear a row to skip that voice.")
                    .font(.caption).foregroundStyle(.secondary)
                field("Heartbeat · bpm", text:$bpm, range: ProfileBatch.heartbeatRange)
                field("Breathing · per minute", text:$breathing, range: ProfileBatch.breathingRange)
                field("Proximity · percent", text:$proximity, range: ProfileBatch.proximityRange)
                ParameterRow(label:"Duration",value:seconds,range:0.1...60,unit:"s")
                Text("Uses current press and state settings, or their defaults. Clips do not loop.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(working)
            Divider()
            if let error { Text(LocalizedStringKey(error)).font(.caption).foregroundStyle(.red) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                if let request = try? selection() {
                    Text("\(request.materials.count) triggers · \(request.patternCount + request.yieldMaterials(in: project).count) patterns")
                        .font(.callout).monospacedDigit()
                }
                Spacer()
                Button("Cancel") {
                    if let job { job.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button("Choose Destination…",action:bake).keyboardShortcut(.defaultAction).disabled(working)
            }
        }.padding(24).frame(width:480).interactiveDismissDisabled(working)
            .onDisappear { job?.cancel() }
    }

    private func field(_ label: LocalizedStringKey, text: Binding<String>, range: ClosedRange<Int>) -> some View {
        HStack {
            Text(label).frame(width:165,alignment:.leading)
            TextField(label,text:text).labelsHidden()
            Text(verbatim: "\(range.lowerBound)–\(range.upperBound)")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width:55,alignment:.trailing)
        }
    }

    private func bake() {
        do {
            let batch = try selection()
            guard !batch.materials.isEmpty || batch.patternCount > 0 else {
                throw StudioError("Choose at least one profile.")
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Profiles.tactilelibrary"
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            let source = project
            error = nil
            job = Task {
                defer { job = nil }
                do {
                    try Task.checkCancellation()
                    let work = Task.detached(priority:.userInitiated) {
                        try Engine.bakeProfiles(batch,from:source,to:destination)
                    }
                    _ = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    finished(destination)
                    dismiss()
                } catch is CancellationError {
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }
}
