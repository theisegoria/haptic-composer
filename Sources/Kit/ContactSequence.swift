import Foundation
import HapticRuntime

/// An editable copy of the complete event input. A row keeps its source
/// index across moves and duplicates so host-specific metadata stays with it.
public struct ContactSequence: Sendable {
    public struct Item: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let event: Event
        fileprivate let sourceIndex: Int?
        fileprivate let resolvedDuration: Double?

        /// Geometry belongs to the draft row. A background render may still
        /// describe a previous edit, or have no entry for a new contact.
        public var span: Review.Span? {
            guard (0...60).contains(event.time), let resolvedDuration else { return nil }
            return Review.Span(startFrame: Int((event.time * Double(ContactSequence.rate)).rounded()),
                               duration: resolvedDuration)
        }

        fileprivate func moving(to frame: Int) -> Item {
            var shifted = event
            shifted.time = Double(frame) / Double(ContactSequence.rate)
            return Item(id: id, event: shifted, sourceIndex: sourceIndex, resolvedDuration: resolvedDuration)
        }
    }

    public struct Review: Sendable {
        public struct Span: Equatable, Sendable {
            public let startFrame, frames: Int
            public let duration: Double
            public var endFrame: Int { startFrame + frames }
            public var latestStartFrame: Int {
                let rate = ContactSequence.rate
                // Start with the runtime's last legal frame. Check authored
                // seconds directly, as in Recipe, to avoid rounding an exact
                // decimal duration (e.g. 0.168 s) up to an extra frame.
                let candidate = rate * 60 - frames
                return Double(candidate) / Double(rate) + duration <= 60 ? candidate : candidate - 1
            }

            fileprivate init(startFrame: Int, duration: Double) {
                self.startFrame = startFrame
                self.duration = duration
                frames = Recipe.durationFrames(duration)
            }
        }

        public let project: Project
        public let frames, queuePeak, drains, voiceSteals: Int
        public let spans: [UUID: Span]
        let fixedStateFrames: [Int]
        fileprivate let sourceItems: [Item]
        fileprivate let starts: [Int: Int]

        public func simultaneous(with id: UUID) -> Int {
            guard let frame = spans[id]?.startFrame else { return 0 }
            return starts[frame] ?? 0
        }

        public func export(to destination: URL) throws {
            guard let data = project.input else { throw StudioError("There is no event sequence to export.") }
            try ContactSequence.publish(data, to: destination, extension: "json")
        }
    }

    public static let rate = Int(HC_RATE)
    public static let limit = 4096
    private let source: Data
    private let context: RecipeContext
    private var original: [Event] { context.source.events }
    private let latestStart: [Contact: Int]
    public private(set) var items: [Item]
    public let materialIDs: [String]

    /// Resolve just the edited contact, including its material and tag rules.
    /// Start at zero so a tail past 60 seconds can still be dragged back in.
    private static func duration(_ event: Event, in context: RecipeContext) -> Double? {
        if let duration = event.duration { return (0.005...60).contains(duration) ? duration : nil }
        var contact = event
        contact.time = 0
        return try? Recipe(contact, in: context).duration
    }

    public init(_ project: Project) throws {
        let data = try project.input ?? JSONEncoder().encode(Bench.demo)
        var bench = try Bench.read(data)
        try bench.validate()
        bench.includeMaterials(from: project.bench)
        let context = try RecipeContext(project, source: bench)
        // Auto durations depend on the selected material library, damping
        // and rules. Keep an inserted contact within the same 60 s limit.
        latestStart = try Dictionary(uniqueKeysWithValues: Contact.allCases.map { kind in
            let recipe = try Recipe(Event(kind: kind, time: 0), in: context)
            return (kind, Review.Span(startFrame: 0, duration: recipe.duration).latestStartFrame)
        })
        source = data
        self.context = context
        items = try bench.events.enumerated().map { index, event in
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            return Item(id: UUID(), event: event, sourceIndex: index,
                        resolvedDuration: Self.duration(event, in: context))
        }
        materialIDs = Set(context.settings.materials.map(\.id) + Array(Material.stock.keys) +
                          Array((bench.materials ?? [:]).keys)).sorted()
    }

    public var hasChanges: Bool {
        items.count != original.count || items.enumerated().contains { i, row in
            row.sourceIndex != i || row.event != original[i]
        }
    }

    public mutating func update(_ id: UUID, event: Event) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var updated = event
        if updated.kind != .slide { updated.stickSlip = nil }
        if updated == items[i].event { return }
        items[i] = Item(id: id, event: updated, sourceIndex: items[i].sourceIndex,
                        resolvedDuration: Self.duration(updated, in: context))
    }

    /// Numeric entry and single-frame steps use the current draft, even if
    /// the preview still describes a different contact or duration.
    @discardableResult public mutating func setStartFrame(_ frame: Int, for id: UUID) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }), let span = items[i].span else { return false }
        // A valid fractional start can round one frame beyond the last
        // legal whole-frame start. Re-entering the displayed frame or
        // stepping against a boundary must not silently retime that row.
        let requested = min(max(0, frame), max(span.startFrame, span.latestStartFrame))
        if requested == span.startFrame, span.endFrame <= 60 * Self.rate,
           items[i].event.time + span.duration <= 60 { return false }
        items[i] = items[i].moving(to: min(requested, span.latestStartFrame))
        return true
    }

    /// A pointer gesture snaps to whole actuator frames. Edits in seconds
    /// keep their input precision until the standard bake rounds to a frame.
    public mutating func moveStart(_ id: UUID, toFrame frame: Int, length: Int, duration: Double? = nil) {
        guard (15...Self.rate * 60).contains(length),
              let i = items.firstIndex(where: { $0.id == id }) else { return }
        let row = items[i]
        let limit: Int
        if let span = row.span {
            limit = span.latestStartFrame
        } else {
            // An invalid field can temporarily leave a draft without a recipe.
            var last = Self.rate * 60 - length
            if let actual = row.resolvedDuration ?? row.event.duration ?? duration, (0.005...60).contains(actual) {
                last = min(last, Review.Span(startFrame: 0, duration: actual).latestStartFrame)
            }
            limit = last
        }
        items[i] = row.moving(to: min(max(0, frame), limit))
    }

    @discardableResult public mutating func add(_ kind: Contact, at frame: Int) -> UUID? {
        guard items.count < Self.limit else { return nil }
        let time = Double(min(max(0, frame), latestStart[kind] ?? 0)) / Double(Self.rate)
        let event = Event(kind: kind, time: time)
        let row = Item(id: UUID(), event: event, sourceIndex: nil,
                       resolvedDuration: Self.duration(event, in: context))
        items.append(row)
        return row.id
    }

    /// Never move an appended contact earlier to make room for its tail.
    @discardableResult public mutating func add(_ kind: Contact, after id: UUID) -> UUID? {
        guard let span = items.first(where: { $0.id == id })?.span,
              let last = latestStart[kind], span.endFrame <= last else { return nil }
        return add(kind, at: span.endFrame)
    }

    @discardableResult public mutating func duplicate(_ id: UUID) -> UUID? {
        guard items.count < Self.limit, let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        let row = Item(id: UUID(), event: items[i].event, sourceIndex: items[i].sourceIndex,
                       resolvedDuration: items[i].resolvedDuration)
        items.insert(row, at: i + 1)
        return row.id
    }

    @discardableResult public mutating func remove(_ id: UUID) -> UUID? {
        guard items.count > 1, let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        items.remove(at: i)
        return items[min(i, items.count - 1)].id
    }

    public mutating func reorder(_ id: UUID, offset: Int) {
        guard offset == -1 || offset == 1, let i = items.firstIndex(where: { $0.id == id }),
              items.indices.contains(i + offset) else { return }
        items.swapAt(i, i + offset)
    }

    /// Retain every row and its host fields. Only explicitly shifted
    /// contacts acquire a new frame-aligned timestamp.
    func movingStarts(_ moves: [ContactSchedule.Move]) -> Self {
        var result = self
        for move in moves {
            result.items[move.index] = items[move.index].moving(to: move.startFrame)
        }
        return result
    }

    /// Keep the first row at its original time. Put the rest on successive
    /// free start frames, never shifting another group or shortening a tail.
    /// The whole operation is refused if the review is stale or time runs out.
    @discardableResult public mutating func stagger(_ id: UUID, using review: Review) -> Bool {
        guard items == review.sourceItems, review.simultaneous(with: id) > 1,
              let frame = review.spans[id]?.startFrame else { return false }
        var result = items
        var cursor = frame
        for (i, row) in items.enumerated() {
            guard let span = review.spans[row.id], span.startFrame == frame else { continue }
            if cursor != frame {
                while review.starts[cursor] != nil { cursor += 1 }
                guard cursor <= span.latestStartFrame else { return false }
                result[i] = row.moving(to: cursor)
            }
            cursor += 1
        }
        items = result
        return true
    }

    private func eventData() throws -> Data {
        guard hasChanges else { return source }
        guard var root = try JSONSerialization.jsonObject(with: source) as? [String: Any],
              let rows = root["events"] as? [[String: Any]], rows.count == original.count else {
            throw StudioError("Could not read the original event fields.")
        }
        let encoder = JSONEncoder()
        func fields(_ event: Event) throws -> [String: Any] {
            guard let values = try JSONSerialization.jsonObject(with: encoder.encode(event)) as? [String: Any] else {
                throw StudioError("Could not encode the event.")
            }
            return values
        }
        var result = [[String: Any]]()
        result.reserveCapacity(items.count)
        for item in items {
            try Task.checkCancellation()
            guard let i = item.sourceIndex else { result.append(try fields(item.event)); continue }
            var row = rows[i]
            if item.event != original[i] {
                // Remove only old typed keys. Extra root, material and event
                // fields stay in the document, even when a row is duplicated.
                for key in try fields(original[i]).keys { row.removeValue(forKey: key) }
                row.merge(try fields(item.event)) { _, edited in edited }
            }
            result.append(row)
        }
        root["events"] = result
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public func review() throws -> Review {
        try checkedDraft().review
    }

    func checkedDraft(blockFrames: Int = Int(HC_REPORT_FRAMES)) throws -> (review: Review, bake: Bake) {
        var next = context.project
        if next.bench.singleEvent { next.bench.singleEvent = false }
        next.input = try eventData()
        next.inputName = context.project.inputName ?? "Contacts.json"
        try Task.checkCancellation()
        let bake = try Bake(next, blockFrames: blockFrames)
        let ordered = items.sorted { ($0.event.time * Double(Self.rate)).rounded() < ($1.event.time * Double(Self.rate)).rounded() }
        var spans = [UUID: Review.Span]()
        var starts = [Int: Int]()
        for (row, recipe) in zip(ordered, bake.recipes) {
            spans[row.id] = .init(startFrame: recipe.start, duration: recipe.duration)
            starts[recipe.start, default: 0] += 1
        }
        let review = Review(project: next, frames: bake.frames, queuePeak: bake.queuePeak,
                            drains: bake.queueFlushes, voiceSteals: bake.stolen, spans: spans,
                            fixedStateFrames: bake.events.compactMap { $0.event.type == HC_EVENT_STATE ? Int($0.frame) : nil },
                            sourceItems: items, starts: starts)
        return (review, bake)
    }

    private static func publish(_ data: Data, to url: URL, extension ext: String) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == ext else {
            throw StudioError("Choose a new .\(ext) file.")
        }
        try data.write(to: url, options: .withoutOverwriting)
    }

    static func command(_ arguments: [String]) throws -> String {
        guard arguments.count > 1 else { throw StudioError(Engine.help) }
        func url(_ i: Int) -> URL { URL(fileURLWithPath: arguments[i]) }
        func editOutput(startingAt index: Int) throws -> (url: URL, keepHistory: Bool) {
            var options = arguments.dropFirst(index)
            let keep = options.first == "--keep-history" || options.last == "--keep-history"
            if options.first == "--keep-history" { options.removeFirst() }
            else if keep { options.removeLast() }
            guard options.count == 2, options.first == "--out", let path = options.last else {
                throw StudioError(Engine.help)
            }
            return (URL(fileURLWithPath: path), keep)
        }
        switch arguments[1] {
        case "plan":
            return try ContactSchedule.command(arguments)
        case "export" where arguments.count == 5 && arguments[3] == "--out":
            let sequence = try Self(Project.read(Data(contentsOf: url(2))))
            try sequence.review().export(to: url(4))
            return sequence.items.count == 1 ? "Exported 1 contact." : "Exported \(sequence.items.count) contacts."
        case "import":
            let output = try editOutput(startingAt: 4)
            let source = try RulesEdit(url(2))
            var project = source.project
            project.input = try Data(contentsOf: url(3))
            project.inputName = url(3).lastPathComponent
            let sequence = try Self(project)
            let result = try sequence.review()
            let bytes = try source.encoded(result.project, op: "Import Contacts", keepHistory: output.keepHistory)
            try publish(bytes, to: output.url, extension: Studio.projectExtension)
            let unit = sequence.items.count == 1 ? "contact" : "contacts"
            return "Imported \(sequence.items.count) \(unit), \(result.frames) stereo frames."
        case "stagger" where arguments.count >= 5 && arguments[3] == "--event":
            let output = try editOutput(startingAt: 5)
            let source = try RulesEdit(url(2))
            var sequence = try Self(source.project)
            guard let index = Int(arguments[4]), sequence.items.indices.contains(index) else {
                throw StudioError("Choose a zero-based event index within the sequence.")
            }
            let prior = try sequence.review()
            let id = sequence.items[index].id
            let count = prior.simultaneous(with: id)
            guard count > 1 else { throw StudioError("Only one contact starts on this frame.") }
            guard sequence.stagger(id, using: prior) else {
                throw StudioError("The staggered contacts would extend beyond 60 seconds.")
            }
            let next = try sequence.review()
            let bytes = try source.encoded(next.project, op: "Stagger Contacts", keepHistory: output.keepHistory)
            try publish(bytes, to: output.url, extension: Studio.projectExtension)
            return "Staggered \(count) contacts. Peak queue \(prior.queuePeak) → \(next.queuePeak), voice steals \(prior.voiceSteals) → \(next.voiceSteals)."
        default: throw StudioError(Engine.help)
        }
    }
}
