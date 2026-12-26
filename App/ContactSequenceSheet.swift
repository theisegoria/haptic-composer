import AppKit
import SwiftUI
import StudioKit
import UniformTypeIdentifiers

struct ContactSequenceSheet: View {
    @State private var source: Project
    @State private var initial: ContactSequence?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss
    private let apply: (Project, Project) throws -> Void

    init(source: Project, apply: @escaping (Project, Project) throws -> Void) {
        _source = State(initialValue: source)
        self.apply = apply
    }

    var body: some View {
        Group {
            if let initial {
                SequenceEditor(sequence: initial, singleContact: source.bench.singleEvent) { updated in
                    try apply(source, updated)
                }
            } else {
                VStack(spacing: 16) {
                    if let issue { Text(issue) }
                    else { ProgressView("Reading contact sequence…") }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }.frame(width: 380).padding(22)
            }
        }.task {
            do { initial = try await Self.read(source) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    @concurrent private static func read(_ project: Project) async throws -> ContactSequence {
        try ContactSequence(project)
    }
}

private struct SequenceEditor: View {
    let singleContact: Bool
    let apply: (Project) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sequence: ContactSequence
    @State private var selected: UUID?
    @State private var revision = 0
    @State private var validated = -1
    @State private var review: ContactSequence.Review?
    @State private var issue: String?
    @State private var destination: URL?
    @State private var saved = false
    @State private var planning = false

    init(sequence: ContactSequence, singleContact: Bool, apply: @escaping (Project) throws -> Void) {
        self.singleContact = singleContact
        self.apply = apply
        _sequence = State(initialValue: sequence)
        _selected = State(initialValue: sequence.items.first?.id)
    }

    private var index: Int? { sequence.items.firstIndex { $0.id == selected } }
    private var full: Bool { sequence.items.count >= ContactSequence.limit }
    private var valid: Bool { revision == validated && review != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Contact Sequence", systemImage: "list.bullet.rectangle").font(.title2.bold())
                Spacer()
                if singleContact { Text("Apply switches the bench to Events.").foregroundStyle(.secondary) }
                Text(verbatim: "\(sequence.items.count.formatted()) / 4,096").monospacedDigit()
            }
            ContactTimeline(items: sequence.items, selected: $selected) { id, start, length in
                sequence.moveStart(id, toFrame: start, length: length)
                changed()
            }
            Divider()
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    commands
                    eventList
                    Text("For equal start frames, the list sets the order.").font(.caption).foregroundStyle(.secondary)
                }.frame(width: 363)
                Divider()
                if let index {
                    let row = sequence.items[index]
                    VStack(alignment: .leading, spacing: 10) {
                        ContactInspector(event: binding(for: row), startFrame: frameBinding(for: row),
                                         materialIDs: sequence.materialIDs, span: row.span).id(row.id)
                        if valid, let review, review.simultaneous(with: row.id) > 1 {
                            HStack {
                                Text("Same start frame").foregroundStyle(.secondary)
                                Text(review.simultaneous(with: row.id), format: .number).monospacedDigit()
                                Spacer()
                                Button("Stagger Contacts", systemImage: "align.horizontal.left") {
                                    if sequence.stagger(row.id, using: review) { changed() }
                                    else { issue = String(localized: "These contacts would extend beyond 60 seconds.") }
                                }.help("Keep the first contact and move the others to successive free start frames.")
                            }.font(.callout)
                        }
                    }
                } else {
                    Text("Select a contact to edit.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(height: 287)
            Divider()
            summary
            HStack {
                Button("Export Events…", systemImage: "square.and.arrow.down") { export() }
                    .disabled(!valid)
                Button("Plan Starts…", systemImage: "clock.badge.checkmark") { planning = true }
                    .disabled(!valid)
                if saved { Label("Events exported.", systemImage: "checkmark") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Sequence") {
                    guard let review, valid else { return }
                    do { try apply(review.project); dismiss() }
                    catch { issue = error.localizedDescription }
                }.disabled(!valid || (!sequence.hasChanges && !singleContact))
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 860)
        .disabled(destination != nil)
        .sheet(isPresented: $planning) {
            ContactScheduleSheet(sequence: sequence) { proposal in
                sequence = proposal
                changed()
            }
        }
        .task(id: revision) {
            let version = revision
            issue = nil
            do {
                if version > 0 { try await Task.sleep(for: .milliseconds(120)) }
                let result = try await Self.validate(sequence)
                try Task.checkCancellation()
                guard revision == version else { return }
                review = result
                validated = version
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .task(id: destination) {
            guard let destination, let review else { return }
            defer { self.destination = nil }
            do {
                try await Self.write(review, to: destination)
                saved = true
                issue = nil
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func changed() {
        revision += 1
        issue = nil
        saved = false
    }

    private func binding(for row: ContactSequence.Item) -> Binding<Event> {
        Binding(get: { sequence.items.first(where: { $0.id == row.id })?.event ?? row.event },
                set: { sequence.update(row.id, event: $0); changed() })
    }

    private func frameBinding(for row: ContactSequence.Item) -> Binding<Int> {
        Binding(get: { sequence.items.first(where: { $0.id == row.id })?.span?.startFrame ?? 0 },
                set: { if sequence.setStartFrame($0, for: row.id) { changed() } })
    }

    private var commands: some View {
        HStack(spacing: 7) {
            Menu("Add Contact", systemImage: "plus") {
                ForEach(Contact.allCases, id: \.self) { kind in
                    Button(kind.title) {
                        guard let selected else { return }
                        guard let added = sequence.add(kind, after: selected) else {
                            issue = String(localized: "These contacts would extend beyond 60 seconds.")
                            return
                        }
                        self.selected = added
                        changed()
                    }
                }
            }.labelStyle(.titleAndIcon).fixedSize()
                .disabled(full || index.flatMap { sequence.items[$0].span } == nil)
            Spacer()
            Button("Duplicate", systemImage: "plus.square.on.square") {
                guard let selected else { return }
                self.selected = sequence.duplicate(selected)
                changed()
            }.help("Duplicate at the same start time").disabled(full || selected == nil)
            Button("Move earlier in list", systemImage: "arrow.up") {
                guard let selected else { return }
                sequence.reorder(selected, offset: -1)
                changed()
            }.help("Move earlier in list").disabled(index == nil || index == 0)
            Button("Move later in list", systemImage: "arrow.down") {
                guard let selected else { return }
                sequence.reorder(selected, offset: 1)
                changed()
            }.help("Move later in list").disabled(index == nil || index == sequence.items.count - 1)
            Button("Remove contact", systemImage: "trash") { remove() }
                .help("Remove contact").disabled(selected == nil || sequence.items.count <= 1)
        }.labelStyle(.iconOnly)
    }

    private func remove() {
        guard let selected, sequence.items.count > 1 else { return }
        self.selected = sequence.remove(selected)
        changed()
    }

    private var eventList: some View {
        ScrollViewReader { scroll in
            List(selection: $selected) {
                ForEach(sequence.items.enumerated(), id: \.element.id) { index, row in
                    HStack(spacing: 8) {
                        Circle().fill(row.event.kind.tint).frame(width: 8, height: 8)
                        Text(verbatim: "[\(index)]").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .leading)
                        Text(verbatim: String(format: "%.4f s", row.event.time)).monospacedDigit().frame(width: 78, alignment: .trailing)
                        Text(row.event.kind.title).fontWeight(.medium).fixedSize()
                        Spacer()
                        Text(verbatim: row.event.tag ?? row.event.materialB ?? "wood")
                            .foregroundStyle(.secondary).lineLimit(1)
                    }.tag(row.id).accessibilityElement(children: .combine)
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onDeleteCommand { remove() }
            .onChange(of: selected) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }

    private var summary: some View {
        HStack(spacing: 11) {
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
            } else if valid, let review {
                Text("Frames").foregroundStyle(.secondary)
                Text(review.frames, format: .number)
                Divider()
                Text("Peak queue depth").foregroundStyle(.secondary)
                Text(review.queuePeak, format: .number)
                Divider()
                Text("Extra drains").foregroundStyle(.secondary)
                Text(review.drains, format: .number)
                Divider()
                Text("Voice steals").foregroundStyle(.secondary)
                Text(review.voiceSteals, format: .number)
            } else { ProgressView("Checking contacts…").controlSize(.small) }
            Spacer()
        }.font(.callout).monospacedDigit().frame(minHeight: 21, maxHeight: 40)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Contacts.json"
        if panel.runModal() == .OK { destination = panel.url }
    }

    @concurrent private static func validate(_ sequence: ContactSequence) async throws -> ContactSequence.Review {
        try sequence.review()
    }

    @concurrent private static func write(_ review: ContactSequence.Review, to url: URL) async throws {
        try review.export(to: url)
    }
}

private struct ContactInspector: View {
    @Binding var event: Event
    @Binding var startFrame: Int
    let materialIDs: [String]
    let span: ContactSequence.Review.Span?
    private let number = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...6))

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Picker("Contact type", selection: $event.kind) {
                    ForEach(Contact.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
                }.fixedSize()
                Spacer()
                if let span {
                    HStack(spacing: 4) {
                        Text("Start frame").foregroundStyle(.secondary)
                        TextField("Start frame", value: $startFrame, format: .number.grouping(.never))
                            .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 72)
                        Stepper("Start frame", value: $startFrame, in: 0...max(span.startFrame, span.latestStartFrame))
                            .labelsHidden().fixedSize()
                    }
                    .help("Enter a frame or step by one frame. Three frames equal one millisecond.")
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text("Start (s)")
                    TextField("Start (s)", value: $event.time, format: number).labelsHidden()
                    optional("Duration (s)", $event.duration)
                }
                GridRow {
                    material("Material A", $event.materialA, defaultID: "steel")
                    material("Material B", $event.materialB, defaultID: "wood")
                }
                GridRow {
                    optional("Gain", $event.gain)
                    optional("Pan", $event.pan)
                }
                GridRow {
                    optional("Mass (kg)", $event.massKg)
                    if event.kind == .roll || event.kind == .slide { optional("Speed (m/s)", $event.speedMps) }
                    else { optional("Drop (m)", $event.dropM) }
                }
            }
            HStack {
                TextField("Event tag", text: Binding(get: { event.tag ?? "" },
                    set: { event.tag = $0.isEmpty ? nil : $0 }), prompt: Text("No tag"))
                if event.kind == .slide {
                    Toggle("Stick-slip", isOn: Binding(get: { event.stickSlip == true },
                                                     set: { event.stickSlip = $0 ? true : nil }))
                }
            }
            Text("Blank values use the project or event defaults. Gain ranges from 0 to 2 and pan from −1 to 1.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .textFieldStyle(.roundedBorder).font(.callout)
    }

    @ViewBuilder private func optional(_ label: LocalizedStringKey, _ value: Binding<Double?>) -> some View {
        Text(label)
        TextField(label, value: value, format: number, prompt: Text("Auto")).labelsHidden()
    }

    @ViewBuilder private func material(_ label: LocalizedStringKey, _ value: Binding<String?>, defaultID: String) -> some View {
        Text(label)
        Picker(label, selection: value) {
            Text(verbatim: "· " + defaultID).tag(String?.none)
            ForEach(materialIDs, id: \.self) { id in Text(verbatim: id).tag(Optional(id)) }
        }.labelsHidden().lineLimit(1)
    }
}
