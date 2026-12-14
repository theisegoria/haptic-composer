import Foundation
import HapticRuntime
import Darwin

/// Read a finished local test without creating a port or running a director.
/// Recorded mode transitions and simulated host decisions remain separate.
public enum TriggerReview {
    public enum Kind: String, Codable, Sendable {
        case feedbackRequested, feedbackObserved, offRequested, resetRequested, yield
        var mode: TriggerTrial.Mode? {
            switch self {
            case .feedbackRequested: .feedback
            case .offRequested, .resetRequested: .off
            default: nil
            }
        }
    }

    public enum Response: String, Codable, Sendable {
        case observed, superseded, unobserved
    }

    public struct Step: Encodable, Sendable {
        public let ms: UInt64
        public let kind: Kind
        public let travel: Double
        public let response: Response?
        public let observedAfterMS: UInt64?
    }

    public struct Timing: Encodable, Sendable {
        public let source: TriggerTrial.Source
        public let changes, omitted, pressed, released, queueHighWater: Int
        public let maxServiceGapMS, lastReadbackMS: UInt64
        public let resetCheck: TriggerTrial.ResetCheck
        public let observed, superseded, unobserved: Int
        public let medianReadbackMS: Double?
        public let maximumReadbackMS: UInt64?
        public let maximumReportedInputAgeMS: Double?
    }

    public struct Recording: Encodable, Sendable {
        public let ended: TriggerTrial.End
        public let elapsedMS: UInt64
        public let samples: Int
        public let peakTravel, gain: Double
        public let material: String
        public let feedbackRequests, offRequests, fractures: Int
        public let timing: Timing?
        public let events: [Step]
    }

    public struct Prediction: Encodable, Sendable {
        public let material: String
        public let strengths: [Int]
        public let yieldForceN: Double?
        public let onYield: PressAction.Response
        public let durationMS: UInt64
        public let events: [Step]
        public var yields: Int { events.count { $0.kind == .yield } }
    }

    public enum Block: String, Codable, Sendable {
        case legacy, noSamples, interrupted, serviceGap, omittedChanges, timeLimit, queueFull, resetPending
        public var label: String {
            switch self {
            case .legacy: "This earlier report has no saved input changes."
            case .noSamples: "No input samples were recorded."
            case .interrupted: "The test ended before the input trace was complete."
            case .serviceGap: "The input service gap exceeded 250 ms."
            case .omittedChanges: "The report omitted input changes."
            case .timeLimit: "The input trace extends beyond the 12-second test."
            case .queueFull: "The input queue filled and may have lost changes."
            case .resetPending: "The off-mode check was still running."
            }
        }
    }

    public struct Report: Encodable, Sendable {
        public let format = "haptic.trigger-review.v1"
        public let recorded: Recording
        public let replayBlocked: Block?
        public let modeledOriginal, modeledProject: Prediction?

        public func json() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            return String(decoding:try encoder.encode(self),as:UTF8.self)
        }
    }

    private static let maximumBytes = 8 << 20

    public static func read(_ url: URL, project: Project? = nil) throws -> Report {
        let invalid = StudioError("Choose a regular trigger test JSON file up to 8 MiB.")
        guard url.isFileURL else { throw invalid }
        // Check the opened file, not cached URL metadata for an earlier save.
        let descriptor = open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw invalid }
        let handle = FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= maximumBytes else { throw invalid }
        let size = Int(info.st_size)
        var bytes = Data()
        while bytes.count <= size, let block = try handle.read(upToCount:size+1-bytes.count), !block.isEmpty {
            bytes.append(block)
        }
        guard bytes.count == size else {
            throw StudioError("The saved trigger test changed while reading.")
        }
        return try inspect(bytes,project:project)
    }

    public static func inspect(_ data: Data, project: Project? = nil) throws -> Report {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard data.count <= maximumBytes, let file = try? decoder.decode(TriggerArchive.self,from:data) else {
            throw StudioError("Choose a complete saved right-trigger test.")
        }
        let recording = try file.validated()
        if let project {
            try project.bench.validate()
            guard project.bench.press != nil else { throw StudioError("Enable Material press in Mechanisms.") }
        }
        let block = file.block
        guard block == nil, let changes = file.trace?.inputs else {
            return Report(recorded:recording,replayBlocked:block,modeledOriginal:nil,modeledProject:nil)
        }
        // A watchdog tick just after the deadline may record a few extra host
        // milliseconds. Never advance the model beyond the actual test window.
        let end = min(recording.elapsedMS,TriggerTrial.durationMS)
        let original = try predict(file.header.action,materials:[file.material],inputs:changes,end:end)
        var alternative: Prediction?
        if let project, let action = project.bench.press {
            alternative = try predict(action,materials:project.bench.materials,inputs:changes,end:end)
        }
        return Report(recorded:recording,replayBlocked:nil,modeledOriginal:original,modeledProject:alternative)
    }

    /// Changes in one millisecond retain their original order. Empty ticks keep
    /// the previous position. This models a 1 kHz host, not the original pump.
    private static func predict(_ action: PressAction, materials: [SurfacePreset],
                                inputs: [TriggerTrial.Input], end: UInt64) throws -> Prediction {
        let curve = try action.compile(materials)
        let strengths = curve.map { UInt8($0.strength) }
        let depths = action.depthTableM ?? []
        var state = hc_press_state(), steps = [Step]()
        var travel = 0.0, index = 0, requested = false
        func record(_ kind: Kind, at ms: UInt64) {
            steps.append(Step(ms:ms,kind:kind,travel:travel,response:nil,observedAfterMS:nil))
        }
        func sample(_ now: UInt64) throws {
            let flags = depths.withUnsafeBufferPointer { table in
                hc_press_predict(&state,now,travel,table.isEmpty ? nil : table.baseAddress,strengths,
                                 curve[9].forceN,action.yieldForceN ?? 0,action.onYield == .break ? 1:0,
                                 TriggerTrial.intervalMS)
            }
            guard flags >= 0 else { throw StudioError("Cannot model this input trace.") }
            if flags & Int32(HC_PRESS_CURVE) != 0 {
                requested = true
                record(.feedbackRequested,at:now)
            }
            if flags & Int32(HC_PRESS_OFF) != 0, requested {
                requested = false
                record(.offRequested,at:now)
            }
            if flags & Int32(HC_PRESS_CRACK) != 0 { record(.yield,at:now) }
        }
        for ms in 0...end {
            if ms.isMultiple(of:128) { try Task.checkCancellation() }
            if index < inputs.count, inputs[index].ms == ms {
                repeat {
                    travel = inputs[index].travel
                    try sample(ms)
                    index += 1
                } while index < inputs.count && inputs[index].ms == ms
            } else if ms < TriggerTrial.durationMS {
                // A final poll can submit a pending profile just before Stop
                // resets it at the same timestamp. The timeout never polls.
                try sample(ms)
            }
        }
        if requested { record(.resetRequested,at:end) }
        return Prediction(material:action.material,strengths:curve.map(\.strength),
                          yieldForceN:action.yieldForceN,onYield:action.onYield,durationMS:end,events:steps)
    }

    public static let usage = "  \(Studio.cli) inspect-trial <test.json> [--rules <project.hapticrules>] [--require-replay] [--json]"

    public static func command(_ arguments: [String]) throws -> String {
        var args = arguments[...]
        let bad = StudioError(usage)
        guard let name = args.popFirst(), !name.isEmpty, !name.hasPrefix("--") else { throw bad }
        var options = Set<String>(), rules: URL?
        while let option = args.popFirst() {
            guard options.insert(option).inserted else { throw bad }
            switch option {
            case "--json", "--require-replay": continue
            case "--rules":
                guard let path = args.popFirst(), !path.isEmpty, !path.hasPrefix("--") else { throw bad }
                rules = URL(fileURLWithPath:path)
            default: throw bad
            }
        }
        let project = try rules.map {
            let timeline = try HistoryTimeline(data:Data(contentsOf:$0),tool:Studio.cli)
            return try Project.read(timeline.current)
        }
        let report = try read(URL(fileURLWithPath:name),project:project)
        if options.contains("--require-replay"), let issue = report.replayBlocked { throw StudioError(issue.label) }
        if options.contains("--json") { return try report.json() }
        let r = report.recorded
        var lines = ["Recorded · \(r.ended.rawValue) at \(r.elapsedMS) ms · samples = \(r.samples) · \(r.material)",
                     "Feedback requests = \(r.feedbackRequests) · off requests = \(r.offRequests) · yield events = \(r.fractures)"]
        if let timing = r.timing {
            lines.append("Mode changes · \(timing.observed) observed · \(timing.superseded) superseded · \(timing.unobserved) unobserved")
            lines.append("Reset check · \(timing.resetCheck.rawValue) · largest service gap \(timing.maxServiceGapMS) ms · queue high water \(timing.queueHighWater)")
            if let median = timing.medianReadbackMS, let longest = timing.maximumReadbackMS {
                lines.append("Recorded mode readback · median \(median) ms · maximum \(longest) ms")
            }
        }
        for step in r.events {
            let response = step.response.map { " · \($0.rawValue)" } ?? ""
            let delay = step.observedAfterMS.map { " in \($0) ms" } ?? ""
            lines.append("\(step.ms) ms\t\(step.kind.rawValue)\t\(step.travel)\(response)\(delay)")
        }
        lines.append("Host mode observations do not measure physical force or actuation delay.")
        if let issue = report.replayBlocked { lines.append("Replay unavailable · \(issue.label)") }
        for (title,model) in [("Saved",report.modeledOriginal),("Project",report.modeledProject)] {
            guard let model else { continue }
            lines.append("\(title) settings · simulated at 1 kHz · \(model.material) · \(model.strengths)")
            lines += model.events.map { "\($0.ms) ms\t\($0.kind.rawValue)\t\($0.travel)" }
        }
        return lines.joined(separator:"\n")
    }
}
