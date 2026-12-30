import SwiftUI
import StudioKit
import UniformTypeIdentifiers

enum ComposerSpace: Int, CaseIterable, Identifiable {
    case materials, rules, bench, mechanisms
    var id: Int { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .materials: "Materials"
        case .rules: "Rules"
        case .bench: "Bench"
        case .mechanisms: "Mechanisms"
        }
    }
    var icon: String { ["tablecells", "list.bullet", "bolt", "slider.vertical.3"][rawValue] }
}

struct Editor: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @Environment(\.appearsActive) private var active
    @SceneStorage("composerWorkspace") private var index = 2
    @SceneStorage("composerInspector") private var inspector = true
    @State private var material: String? = "steel"
    @State private var rule: String? = "impact"
    @State private var time = 0.0
    @State private var session: Engine.Session?
    @State private var eventMaterials = RuleMaterials.EventIndex()
    @State private var playing = false
    @State private var failure: String?
    @State private var output: URL?
    @State private var exportJob: (source: Project, task: Task<Void, Never>)?
    private var exporting: Bool { exportJob != nil }
    @State private var batch = false
    @State private var profiles = false
    @State private var calibration = false
    @State private var comparingTravel = false
    @State private var reviewingTest = false
    @State private var reviewingTiming = false
    @State private var editingContacts = false
    @State private var busy = false
    private var space: ComposerSpace { ComposerSpace(rawValue: index) ?? .bench }
    private var project: Binding<Project> {
        Binding(get: { document.project }, set: { document.change($0, undo: undo, name: index == 2 ? String(localized:"Edit Bench") : String(localized:"Edit Settings")) })
    }
    private var seek: Binding<Double> {
        Binding(get: { time }, set: { playing = false; time = min(1,max(0,$0)) })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<ComposerSpace?>(get: { space }, set: { if let value = $0 { index = value.rawValue } })) {
                Section("Workspaces") {
                    ForEach(ComposerSpace.allCases) { item in
                        Label(item.title, systemImage: item.icon).tag(item)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 138, ideal: Theme.Size.sidebar, max: 220)
        } detail: {
            VStack(spacing: 0) {
                workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                statusBar
            }
            .inspector(isPresented: $inspector) {
                Controls(project: project, space: space, material: material, rule: rule,
                         eventMaterials: eventMaterials, session: session)
                    .inspectorColumnWidth(min: 205, ideal: 235, max: 350)
            }
        }
        .navigationSubtitle(document.project.inputName ?? (document.project.name == Studio.sample ? NSLocalizedString(Studio.sample,comment:"Demo name") : document.project.name))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                primaryAction.labelStyle(.titleAndIcon).primaryStudioAction().keyboardShortcut(.return, modifiers: .command)
                StudioHistoryButton(document:document)
                GameLinkButton(document:document)
                Menu("More", systemImage: "ellipsis.circle") { moreItems }
                Button("Inspector", systemImage: "sidebar.right") { inspector.toggle() }
            }
        }
        .background { menuShortcuts.hidden() }
        .onReceive(NotificationCenter.default.publisher(for: .studioWorkspace)) { event in
            if active, let i = event.object as? Int, ComposerSpace(rawValue: i) != nil { index = i }
        }
        .sheet(isPresented: $batch) { LibrarySheet(project: document.project) { output = $0 } }
        .sheet(isPresented: $comparingTravel) {
            ReviewTravelView(project:document.project)
                .frame(width:900,height:620)
        }
        .sheet(isPresented: $reviewingTest) { TriggerReviewSheet(project:document.project) }
        .sheet(isPresented: $reviewingTiming) { TimingReviewSheet(project: document.project) }
        .sheet(isPresented: $editingContacts) {
            ContactSequenceSheet(source: document.project) { original, next in
                guard document.project == original else {
                    throw StudioError(String(localized: "The project changed. Reopen the contact sequence."))
                }
                document.change(next, undo: undo, name: String(localized: "Edit Contact Sequence"))
                guard document.project == next else {
                    throw StudioError(document.historyIssue ?? String(localized: "Could not update project history."))
                }
                time = 0
            }
        }
        .sheet(isPresented: $calibration) {
            CalibrationSheet(project: document.project) { original, next in
                guard document.project == original else {
                    throw StudioError(String(localized: "The project changed. Review the preferences again."))
                }
                document.change(next, undo: undo, name: String(localized: "Apply Calibration Preferences"))
                guard document.project == next else {
                    throw StudioError(document.historyIssue ?? String(localized: "Could not update project history."))
                }
            }
        }
        .sheet(isPresented: $profiles) { ProfileSheet(project: document.project) { output = $0 } }
        .task(id: document.project.input) {
            let input = document.project.input
            let index = await Self.indexMaterials(input)
            guard !Task.isCancelled, document.project.input == input else { return }
            eventMaterials = index
        }
        .task(id: document.project) { await refresh(document.project) }
        .task(id: playing) { if playing { await play() } }
        .onChange(of: index) { playing = false }
        .onDisappear {
            playing = false
            exportJob?.task.cancel()
        }
        .tint(Theme.accent)
    }

    @ViewBuilder private var workspace: some View {
        switch space {
        case .materials: MaterialList(project: document.project, selected: $material)
        case .rules: RuleList(project: document.project, eventMaterials: eventMaterials, selected: $rule)
        case .bench:
            if let failure {
                ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(LocalizedStringKey(failure)))
            } else if let session {
                BenchView(project: project, session: session, time: seek)
            } else { ProgressView("Preparing bench") }
        case .mechanisms:
            if let action = document.project.bench.press {
                PressEditor(document: document, action: action, materials: document.project.bench.materials)
            } else {
                DialEditor(project: project)
            }
        }
    }

    @ViewBuilder private var moreItems: some View {
        importItem
        if space == .bench { contactsItem }
        Section("Bake") {
            Group {
                bakeItem
                Button("Bake Profiles…") { playing = false; profiles = true }
                Button("Paired Calibration…") { playing = false; calibration = true }
                Button("Compare Trigger Sweeps…") { playing = false; comparingTravel = true }
                    .disabled(document.project.bench.press == nil)
                Button("Review Saved Trigger Test…") { playing = false; reviewingTest = true }
                Button("Review Event Timing…") { playing = false; reviewingTiming = true }
            }.disabled(exporting || busy || failure != nil)
        }
        Section("Export") {
            Group {
                Button("Editable Pattern…") { save("tactilepattern") }
                    .disabled(document.project.bench.states != nil)
                Button("Sampled Library…") { save("tactilelibrary") }
                Button("Trigger Feedback…") { save("tactiletrigger") }
                Button("Signed 8-bit Drive…") { save("s8") }
            }.disabled(exporting || busy || failure != nil)
        }
    }

    /// SwiftUI finds no shortcut in a toolbar menu that is closed, so these items are in the window too, out of sight.
    @ViewBuilder private var menuShortcuts: some View {
        if space != .materials { importItem }
        if space == .bench { contactsItem }
        bakeItem.disabled(exporting || busy || failure != nil)
    }

    @ViewBuilder private var importItem: some View {
        if space == .materials {
            Button("Import Presets…", systemImage: "square.and.arrow.down") { chooseInput(presets: true) }
        } else {
            Button("Import Events…", systemImage: "square.and.arrow.down") { chooseInput(presets: false) }
                .keyboardShortcut("i", modifiers: [.command,.shift])
        }
    }

    private var contactsItem: some View {
        Button("Edit Contacts…", systemImage: "list.bullet.rectangle") {
            playing = false
            editingContacts = true
        }.keyboardShortcut("e", modifiers: [.option, .command])
    }

    private var bakeItem: some View {
        Button("Bake Library…") { playing = false; batch = true }
            .keyboardShortcut("e", modifiers: .command)
    }

    @ViewBuilder private var primaryAction: some View {
        switch space {
        case .materials:
            Button("Add Material", systemImage: "plus") {
                var p = document.project
                let new = SurfacePreset(id: UUID().uuidString, name: "Material \(p.bench.materials.count + 1)")
                p.bench.materials.append(new)
                project.wrappedValue = p
                material = new.id
            }
        case .rules:
            Button("Add Rule", systemImage: "plus") {
                var p = document.project
                let new = ContactRule(id: UUID().uuidString, kind: p.bench.kind, material: p.bench.b)
                p.bench.rules.insert(new, at: 0)
                project.wrappedValue = p
                rule = new.id
            }
        case .bench:
            Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                .accessibilityHint("Play the visual preview only.")
                .disabled(busy || session == nil || failure != nil)
        case .mechanisms:
            Button("Compile", systemImage: "square.and.arrow.up") { save("tactiletrigger") }
                .disabled(exporting)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            if space == .bench {
                Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: [])
                    .disabled(busy || session == nil || failure != nil)
                Slider(value: seek, in: 0...1) { Text("Playhead") }.labelsHidden().frame(minWidth: 65, maxWidth: 200)
                    .accessibilityValue(String(format: "%.1f ms", time * (session?.duration ?? 0) * 1000))
                let duration = session?.duration ?? 0
                Text(String(format: "%.2f / %.2f s", time*duration, duration)).monospacedDigit()
                if playing { Text("On screen only").foregroundStyle(.secondary) }
            } else { Text(space.title).foregroundStyle(.secondary) }
            Spacer()
            if busy || exporting { ProgressView().controlSize(.small) }
            if let exportJob {
                Button("Cancel", role: .cancel) { exportJob.task.cancel() }
            }
            if let output {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
        }.font(.callout).controlSize(.small).frame(height: 36).padding(.horizontal,14)
    }

    private func play() async {
        guard !busy, let session, session.project == document.project else { playing = false; return }
        if time >= 1 { time = 0 }
        let clock = ContinuousClock(), start = time
        let began = clock.now
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            let elapsed = began.duration(to: clock.now).components
            time = min(1,start + (Double(elapsed.seconds) + Double(elapsed.attoseconds)*1e-18) / session.duration)
            if time == 1 { playing = false; break }
        }
    }

    private func refresh(_ p: Project) async {
        if let exportJob, exportJob.source != p { exportJob.task.cancel() }
        busy = true
        playing = false
        time = 0
        output = nil
        do {
            try await Task.sleep(for: .milliseconds(45))
            let result = try await Self.prepare(p)
            try Task.checkCancellation()
            session = result
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            session = nil
            failure = error.localizedDescription
        }
        busy = false
    }

    @concurrent private static func indexMaterials(_ input: Data?) async -> RuleMaterials.EventIndex {
        RuleMaterials.EventIndex(input)
    }

    @concurrent private static func prepare(_ project: Project) async throws -> Engine.Session {
        try Engine.Session(project)
    }

    private func chooseInput(presets: Bool) {
        playing = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = presets ? String(localized:"Choose a JSON array of material presets.") : String(localized:"Choose a bench events file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = document.project
        Task {
            do {
                let imported = try await Task.detached {
                    let data = try Data(contentsOf: url)
                    var p = source
                    if presets {
                        for row in try Workbench.presets(from: data) {
                            p.bench.materials.removeAll { $0.id == row.id }
                            p.bench.materials.append(row)
                        }
                    } else {
                        p.input = data
                        p.inputName = url.lastPathComponent
                        p.bench.singleEvent = false
                    }
                    _ = try Engine.Session(p)
                    return p
                }.value
                guard source == document.project else { throw StudioError(String(localized:"The project changed during import.")) }
                document.change(imported, undo: undo, name: String(localized:"Import"))
                if !presets { index = ComposerSpace.bench.rawValue }
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private func save(_ format: String) {
        guard !exporting else { return }
        playing = false
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.project.name + "." + format
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = document.project
        output = nil
        let task = Task { [session] in
            defer { exportJob = nil }
            do {
                try await Engine.writeEditorExport(to: url, document: {
                    (document.configuration?.fileURL, document.history)
                }) { staged in
                    try Engine.export(source, as: format, to: staged, reusing: session)
                }
                guard !Task.isCancelled, document.project == source else { return }
                output = url
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, document.project == source else { return }
                NSAlert(error: error).runModal()
            }
        }
        exportJob = (source, task)
    }

}
