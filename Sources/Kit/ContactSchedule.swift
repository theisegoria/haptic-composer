import Foundation
import HapticRuntime

/// An explicit offline proposal for one exact event timeline and one
/// host callback size. Constructing a proposal never changes the input.
public struct ContactSchedule: Sendable {
    public enum Status: String, Codable, Sendable {
        case ready, unchanged, delayLimit, timelineLimit
    }

    public enum Reason: String, Codable, Sendable {
        case voiceLimit, callbackLimit, preserveOrder
    }

    public struct Move: Identifiable, Codable, Equatable, Sendable {
        public let index: Int
        public let kind: Contact
        public let originalFrame, startFrame, durationFrames: Int
        public let delayFrames: Int
        public let delayMilliseconds: Double
        public let crossedReleaseFrame: Int?
        public let reason: Reason
        public var id: Int { index }
    }

    public struct FixedState: Codable, Equatable, Sendable {
        public let frame, updates: Int
        public let afterContacts: Bool
    }

    /// Compare the rendered signals on an absolute timeline, treating
    /// missing tail frames as silence. Quantization dither can change even
    /// when the floating-point envelopes still agree.
    public struct Difference: Codable, Equatable, Sendable {
        public let changedScopeFrames, changedDriveValues, maximumDriveDelta: Int
        public let firstChangedFrame: Int?

        fileprivate init(_ a: Bake, _ b: Bake) {
            var scope = 0, values = 0, largest = 0, first: Int?
            for frame in 0..<max(a.frames,b.frames) {
                var changed = false
                for channel in 0..<2 {
                    let i = frame * 2 + channel
                    let old = frame < a.frames ? Int(a.samples[i]) : 0
                    let new = frame < b.frames ? Int(b.samples[i]) : 0
                    let original = frame < a.frames ? a.scope[i] : 0
                    let revised = frame < b.frames ? b.scope[i] : 0
                    if original != revised { changed = true }
                    if old != new {
                        values += 1
                        largest = max(largest, abs(old-new))
                    }
                    if first == nil && (changed || old != new) { first = frame }
                }
                if changed { scope += 1 }
            }
            changedScopeFrames = scope
            changedDriveValues = values
            maximumDriveDelta = largest
            firstChangedFrame = first
        }
    }

    public struct Metrics: Codable, Equatable, Sendable {
        public let frames, queuePeak, extraDrains, voiceSteals: Int
        public let preloadedPeak, preloadedRejections, earlyUpdates: Int
        public let driveSHA256: String

        fileprivate init(_ review: TimingReview) {
            frames = review.renderFrames
            queuePeak = review.queuePeak
            extraDrains = review.intraFrameDrains
            voiceSteals = review.voiceSteals
            preloadedPeak = review.preloadedBlocks.map(\.updates).max() ?? 0
            preloadedRejections = review.rejected
            earlyUpdates = review.earlyUpdates
            driveSHA256 = review.driveSHA256
        }
    }

    public struct Report: Codable, Equatable, Sendable {
        public let version, sampleRate, blockFrames, voiceCapacity, queueCapacity: Int
        public let contactCount, stateUpdates, allowedDelayFrames, requiredDelayFrames: Int
        public let requiredMilliseconds: Double
        public let fixedStates: [FixedState]
        public let status: Status
        public let firstBlockedIndex: Int?
        public let before: Metrics
        public let after: Metrics?
        public let difference: Difference?
        public let moves: [Move]

        public var releaseCrossings: Int { moves.count { $0.crossedReleaseFrame != nil } }

        public func json() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }

        public var summary: String {
            func frames(_ count: Int) -> String { count == 1 ? "1 frame" : "\(count) frames" }
            let amount = String(format: "%.3f", requiredMilliseconds)
            let statusLine: String
            switch status {
            case .ready: statusLine = "Ready to shift \(moves.count) of \(contactCount) contacts."
            case .unchanged: statusLine = "No timing changes needed."
            case .delayLimit: statusLine = "Delay limit exceeded at events[\(firstBlockedIndex ?? 0)]."
            case .timelineLimit: statusLine = "The tail of events[\(firstBlockedIndex ?? 0)] would exceed 60 seconds."
            }
            let timing = "Required delay \(frames(requiredDelayFrames)) (\(amount) ms). Allowed \(frames(allowedDelayFrames))."
            func counts(_ m: Metrics) -> String {
                "Peak queue \(m.queuePeak), extra drains \(m.extraDrains), voice steals \(m.voiceSteals), preloaded rejections \(m.preloadedRejections), early updates \(m.earlyUpdates)."
            }
            var lines = [statusLine, timing, "Before • " + counts(before)]
            if let first = moves.first {
                let ms = String(format: "%.3f", first.delayMilliseconds)
                lines.append("First shift • events[\(first.index)] \(first.originalFrame) → \(first.startFrame) (\(frames(first.delayFrames)), \(ms) ms).")
            }
            if let after { lines.append("Proposed • " + counts(after)) }
            if let difference {
                let frames = difference.changedScopeFrames, values = difference.changedDriveValues
                lines.append("Changed scope frames \(frames), changed drive values \(values), largest step \(difference.maximumDriveDelta).")
            }
            if let release = moves.compactMap(\.crossedReleaseFrame).first {
                let noun = releaseCrossings == 1 ? "contact moves" : "contacts move"
                lines.append("\(releaseCrossings) \(noun) past the fixed state releases at frame \(release).")
            }
            return lines.joined(separator: "\n")
        }
    }

    public let report: Report
    /// Absent for blocked proposals. The caller explicitly opts into
    /// applying this draft, or publishing a new project with --out.
    public let proposal: ContactSequence?

    /// The delay limit only gates acceptance. Reuse measured results for this
    /// exact draft and callback size. Raising a previously blocked limit past
    /// the threshold still requires a fresh render of the proposed timeline.
    public func adjusting(maximumDelayMS: Int, blockFrames: Int) -> ContactSchedule? {
        guard (0...60_000).contains(maximumDelayMS), blockFrames == report.blockFrames else { return nil }
        let allowed = maximumDelayMS * report.sampleRate / 1000
        if allowed == report.allowedDelayFrames { return self }
        let blocked = report.status != .timelineLimit && report.requiredDelayFrames > allowed
        if report.status == .delayLimit && !blocked { return nil }
        let first = blocked ? report.moves.first { $0.delayFrames > allowed }?.index : report.firstBlockedIndex
        let revised = Report(version: report.version, sampleRate: report.sampleRate, blockFrames: blockFrames,
            voiceCapacity: report.voiceCapacity, queueCapacity: report.queueCapacity,
            contactCount: report.contactCount, stateUpdates: report.stateUpdates,
            allowedDelayFrames: allowed, requiredDelayFrames: report.requiredDelayFrames,
            requiredMilliseconds: report.requiredMilliseconds, fixedStates: report.fixedStates,
            status: blocked ? .delayLimit : report.status, firstBlockedIndex: first, before: report.before,
            after: blocked ? nil : report.after, difference: blocked ? nil : report.difference, moves: report.moves)
        return ContactSchedule(report: revised, proposal: blocked ? nil : proposal)
    }

    private init(report: Report, proposal: ContactSequence?) {
        self.report = report
        self.proposal = proposal
    }

    public init(_ sequence: ContactSequence, maximumDelayMS: Int, blockFrames: Int = Int(HC_REPORT_FRAMES)) throws {
        var unused: Project?
        try self.init(sequence, maximumDelayMS: maximumDelayMS, blockFrames: blockFrames, checked: &unused)
    }

    /// The command-line writer can publish the exact project it just checked.
    /// The editor only retains the proposal, without a second encoded input.
    private init(_ sequence: ContactSequence, maximumDelayMS: Int, blockFrames: Int, checked: inout Project?) throws {
        guard (0...60_000).contains(maximumDelayMS), (1...4_096).contains(blockFrames) else {
            throw StudioError("Use a delay budget of 0 to 60,000 ms and a callback size of 1 to 4,096 frames.")
        }
        let rate = Int(HC_RATE), capacity = Int(HC_QUEUE_CAPACITY), voices = Int(HC_VOICES)
        let allowed = maximumDelayMS * rate / 1000
        let (current, originalBake, timing) = try TimingReview.checkedDraft(sequence, blockFrames: blockFrames)
        try Task.checkCancellation()
        guard timing.matchesSingleFrame, current.spans.count == sequence.items.count else {
            throw StudioError("The source timeline did not pass the single-frame check.")
        }

        // Reserve the runtime's actual state commands. Starts precede
        // contacts at frame zero, releases follow contacts on their frame.
        let fixed = Dictionary(grouping: current.fixedStateFrames, by: { $0 })
            .map { FixedState(frame: $0.key, updates: $0.value.count, afterContacts: $0.key > 0) }
            .sorted { $0.frame < $1.frame }
        var counts = [Int: Int]()
        for state in fixed { counts[state.frame / blockFrames, default: 0] += state.updates }
        var ordered = [(index: Int, span: ContactSequence.Review.Span)]()
        for (i,row) in sequence.items.enumerated() {
            guard let span = current.spans[row.id] else { throw StudioError("Missing contact timing.") }
            ordered.append((i, span))
        }
        ordered.sort { ($0.span.startFrame, $0.index) < ($1.span.startFrame, $1.index) }

        // Exact frame lifetimes match lroundf in hc_fire. Even a muted
        // contact consumes a voice until its authored duration expires.
        var freeAt = [Int](repeating: 0, count: voices)
        var moves = [Move]()
        var previous = (-1, -1)
        var required = 0, late: Int?, over: Int?
        for (index,span) in ordered {
            try Task.checkCancellation()
            let firstFree = freeAt.indices.min { freeAt[$0] < freeAt[$1] }!
            // Source indices break equal frame ties. If a formerly later
            // row has a lower index, collapsing the pair would reverse it.
            let earliest = previous.0 + (previous.1 > index ? 1 : 0)
            var start = max(earliest, span.startFrame)
            var reason = Reason.preserveOrder
            if start < freeAt[firstFree] {
                start = freeAt[firstFree]
                reason = .voiceLimit
            }
            while counts[start / blockFrames, default: 0] >= capacity {
                start = (start / blockFrames + 1) * blockFrames
                reason = .callbackLimit
            }
            freeAt[firstFree] = start + span.frames
            counts[start / blockFrames, default: 0] += 1
            previous = (start,index)
            guard start > span.startFrame else { continue }
            let delay = start - span.startFrame
            let release = fixed.first { $0.afterContacts && span.startFrame <= $0.frame && start > $0.frame }
            let move = Move(index: index, kind: sequence.items[index].event.kind, originalFrame: span.startFrame,
                            startFrame: start, durationFrames: span.frames, delayFrames: delay,
                            delayMilliseconds: Double(delay) * 1000 / Double(rate),
                            crossedReleaseFrame: release?.frame, reason: reason)
            moves.append(move)
            required = max(required, delay)
            if over == nil && delay > allowed { over = index }
            if late == nil && (start + span.frames > rate * 60 || Double(start) / Double(rate) + span.duration > 60) {
                late = index
            }
        }

        var after: Metrics?, difference: Difference?
        let status: Status
        if late != nil {
            status = .timelineLimit
            proposal = nil
        } else if over != nil {
            status = .delayLimit
            proposal = nil
        } else if moves.isEmpty {
            status = .unchanged
            proposal = sequence
            after = Metrics(timing)
            difference = Difference(originalBake, originalBake)
        } else {
            let next = sequence.movingStarts(moves)
            let (revised, newBake, comparison) = try TimingReview.checkedDraft(next, blockFrames: blockFrames)
            guard revised.fixedStateFrames == current.fixedStateFrames,
                  comparison.matchesSingleFrame, comparison.voiceSteals == 0, comparison.intraFrameDrains == 0,
                  comparison.rejected == 0, comparison.contactUpdates == timing.contactUpdates,
                  comparison.stateUpdates == timing.stateUpdates else {
                throw StudioError("The proposed timeline did not pass runtime validation.")
            }
            status = .ready
            proposal = next
            checked = revised.project
            after = Metrics(comparison)
            difference = Difference(originalBake, newBake)
        }
        report = Report(version: 1, sampleRate: rate, blockFrames: blockFrames, voiceCapacity: voices,
                        queueCapacity: capacity, contactCount: sequence.items.count, stateUpdates: timing.stateUpdates,
                        allowedDelayFrames: allowed, requiredDelayFrames: required,
                        requiredMilliseconds: Double(required) * 1000 / Double(rate), fixedStates: fixed, status: status,
                        firstBlockedIndex: late ?? over, before: Metrics(timing), after: after, difference: difference, moves: moves)
    }

    static func command(_ arguments: [String]) throws -> String {
        guard arguments.count >= 5 else { throw StudioError(Engine.help) }
        var delay: Int?, block: Int?, output: URL?, json = false
        var i = 3
        while i < arguments.count {
            let option = arguments[i]
            i += 1
            if option == "--json" && !json { json = true; continue }
            guard i < arguments.count else { throw StudioError(Engine.help) }
            let value = arguments[i]
            i += 1
            switch option {
            case "--max-delay-ms" where delay == nil:
                guard let n = Int(value) else { throw StudioError(Engine.help) }
                delay = n
            case "--block-frames" where block == nil:
                guard let n = Int(value) else { throw StudioError(Engine.help) }
                block = n
            case "--out" where output == nil:
                output = URL(fileURLWithPath: value)
            default: throw StudioError(Engine.help)
            }
        }
        guard let delay else { throw StudioError(Engine.help) }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        var history = try HistoryTimeline(data: bytes, tool: Studio.cli)
        let source = try Project.read(history.current)
        guard !source.bench.singleEvent else {
            throw StudioError("Switch the bench to Events or import a sequence before planning contact starts.")
        }
        var checked: Project?
        let schedule = try Self(ContactSequence(source), maximumDelayMS: delay,
                                blockFrames: block ?? Int(HC_REPORT_FRAMES), checked: &checked)
        if let output {
            guard output.pathExtension.lowercased() == Studio.projectExtension else {
                throw StudioError("Choose a new .hapticrules project.")
            }
            guard schedule.proposal != nil else { throw StudioError(schedule.report.summary) }
            var result = bytes
            if schedule.report.status == .ready {
                guard let checked else { throw StudioError("The proposed timeline did not pass runtime validation.") }
                try history.record(checked.encoded(), op: "Plan Contact Starts")
                result = try history.encoded()
            }
            try Task.checkCancellation()
            try result.write(to: output, options: .withoutOverwriting)
        }
        return try json ? schedule.report.json() : schedule.report.summary
    }
}
