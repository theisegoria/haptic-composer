import CryptoKit
import Foundation
import HapticRuntime

/// Offline comparison of exact event dispatch and a host that preloads a
/// callback into a single FIFO before rendering its first sample.
public struct TimingReview: Codable, Equatable, Sendable {
    public struct Block: Codable, Equatable, Identifiable, Sendable {
        public let startFrame: Int
        public fileprivate(set) var updates = 0
        public fileprivate(set) var earlyUpdates = 0
        public fileprivate(set) var worstEarlyFrames = 0
        public fileprivate(set) var rejectedContacts = 0
        public fileprivate(set) var rejectedStates = 0
        public var id: Int { startFrame }
        public var rejected: Int { rejectedContacts + rejectedStates }
    }

    public let schemaVersion: Int
    public let sampleRate: Int
    public let renderFrames: Int
    public let blockFrames: Int
    public let queueCapacity: Int
    public let contactUpdates: Int
    public let stateUpdates: Int
    public let queuePeak: Int
    public let intraFrameDrains: Int
    public let voiceSteals: Int
    public let matchesSingleFrame: Bool
    public let driveSHA256: String
    public let preloadedBlocks: [Block]
    public let overloadedBlocks: Int
    public let earlyUpdates: Int
    public let worstEarlyFrames: Int
    public let rejectedContacts: Int
    public let rejectedStates: Int

    public var updates: Int { contactUpdates + stateUpdates }
    public var rejected: Int { rejectedStates + rejectedContacts }
    public var busiest: Block? { preloadedBlocks.max { $0.updates < $1.updates } }

    public init(project: Project, blockFrames: Int = Int(HC_REPORT_FRAMES)) throws {
        try self.init(project: project, blockFrames: blockFrames, bake: Bake(project, blockFrames: blockFrames))
    }

    /// Keep the plan, timing metrics and waveform comparison on the same render.
    /// Only the reference is independently rendered one frame at a time.
    static func checkedDraft(_ sequence: ContactSequence, blockFrames: Int) throws
        -> (ContactSequence.Review, Bake, TimingReview) {
        let (draft, bake) = try sequence.checkedDraft(blockFrames: blockFrames)
        let review = try TimingReview(project: draft.project, blockFrames: blockFrames, bake: bake)
        return (draft, bake, review)
    }

    private init(project: Project, blockFrames: Int, bake: Bake) throws {
        try Task.checkCancellation()
        let reference = try Bake(project, blockFrames: 1)
        schemaVersion = 1
        sampleRate = Int(HC_RATE)
        renderFrames = bake.frames
        self.blockFrames = blockFrames
        queueCapacity = Int(HC_QUEUE_CAPACITY)
        contactUpdates = bake.recipes.count
        stateUpdates = bake.events.count - contactUpdates
        queuePeak = bake.queuePeak
        intraFrameDrains = bake.queueFlushes
        voiceSteals = bake.stolen
        matchesSingleFrame = bake.samples == reference.samples && bake.scope == reference.scope
        driveSHA256 = SHA256.hash(data: bake.samples.withUnsafeBytes { Data($0) })
            .map { String(format: "%02x", $0) }.joined()

        // Only model nonempty callbacks. At most 4,096 contacts and six
        // state changes, independent of the chosen callback granularity.
        var blocks: [Block] = []
        for entry in bake.events {
            let frame = Int(entry.frame)
            let start = frame / blockFrames * blockFrames
            if blocks.last?.startFrame != start { blocks.append(Block(startFrame: start)) }
            let index = blocks.count - 1
            blocks[index].updates += 1
            if blocks[index].updates > queueCapacity {
                if entry.event.type == HC_EVENT_CONTACT { blocks[index].rejectedContacts += 1 }
                else { blocks[index].rejectedStates += 1 }
            } else if frame > start {
                blocks[index].earlyUpdates += 1
                blocks[index].worstEarlyFrames = max(blocks[index].worstEarlyFrames, frame - start)
            }
        }
        preloadedBlocks = blocks
        overloadedBlocks = blocks.count { $0.rejected > 0 }
        earlyUpdates = blocks.reduce(0) { $0 + $1.earlyUpdates }
        worstEarlyFrames = blocks.map(\.worstEarlyFrames).max() ?? 0
        rejectedContacts = blocks.reduce(0) { $0 + $1.rejectedContacts }
        rejectedStates = blocks.reduce(0) { $0 + $1.rejectedStates }
    }

    public func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

extension Engine {
    static func timingCommand(_ arguments: [String]) throws -> String {
        guard arguments.count >= 2 else { throw StudioError(help) }
        var blockSize = Int(HC_REPORT_FRAMES)
        var events: URL?
        var options: Set<String> = []
        var index = 2
        while index < arguments.count {
            let option = arguments[index]
            guard options.insert(option).inserted else { throw StudioError(help) }
            index += 1
            switch option {
            case "--json": continue
            case "--events" where index < arguments.count:
                events = URL(fileURLWithPath: arguments[index])
            case "--block-frames" where index < arguments.count:
                guard let size = Int(arguments[index]) else { throw StudioError(help) }
                blockSize = size
            default: throw StudioError(help)
            }
            index += 1
        }
        var project = try Project.read(Data(contentsOf: URL(fileURLWithPath: arguments[1])))
        if let events {
            project.bench.singleEvent = false
            project.inputName = events.lastPathComponent
            project.input = try Data(contentsOf: events)
        }
        let review = try TimingReview(project: project, blockFrames: blockSize)
        if options.contains("--json") { return try review.json() }
        func count(_ n: Int, _ noun: String) -> String {
            "\(n) \(noun)\(n == 1 ? "" : "s")"
        }
        return """
        Offline timing • \(count(review.renderFrames,"frame")) at \(review.sampleRate) Hz • \(count(review.blockFrames,"frame")) per callback
        Preloaded FIFO model • \(count(review.overloadedBlocks,"overloaded block")) • \(count(review.rejectedContacts,"contact")) and \(count(review.rejectedStates,"state change")) rejected
        \(count(review.earlyUpdates,"early update")) • up to \(count(review.worstEarlyFrames,"frame")) early
        Timeline • \(count(review.updates,"update")) delivered • \(count(review.intraFrameDrains,"extra drain")) • \(count(review.voiceSteals,"voice steal"))
        Single-frame comparison • \(review.matchesSingleFrame ? "matched" : "MISMATCH")
        """
    }
}
