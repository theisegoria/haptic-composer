import Foundation
import HapticRuntime

/// Main-thread boundary for a ten-position controller. Requests submitted to the
/// platform are distinct from firmware mode observations and perceived force.
@MainActor public protocol TriggerPort: AnyObject {
    var product: String { get }
    var connected: Bool { get }
    var position: Double { get }
    var feedbackObserved: Bool { get }
    var ready: Bool { get }
    func feedback(_ strengths: [Float])
    func off()
}

/// A finite, explicit test of the right trigger. This does not stream the bench
/// or play the director's click. The director supplies the press event flags.
@MainActor public final class TriggerTrial {
    public nonisolated static let durationMS: UInt64 = 12_000
    public nonisolated static let intervalMS: UInt32 = 50
    public nonisolated static let maximumGapMS: UInt64 = 250
    public nonisolated static let maximumRecordedChanges = 16_384
    public enum End: String, Codable, Sendable {
        case stopped, timeout, inactive, disconnected, interrupted, invalidInput, settingsChanged
        case queueFull, staleInput, ownershipLost
    }
    public struct Event: Codable, Sendable {
        public let ms: UInt64
        public let travel: Double
        public let kind: String
    }
    public enum Mode: String, Codable, Sendable { case off, feedback, other }
    public enum Source: String, Codable, Sendable { case direct, buffered, recovery }
    public struct Input: Codable, Sendable {
        public let ms: UInt64
        public let travel: Double
        public let source: Source
        public let inputElapsedMS, reportedAgeMS: Double?
    }
    public struct Request: Codable, Sendable {
        public let ms: UInt64
        public let mode: Mode
        public fileprivate(set) var observedAfterMS: UInt64?
    }
    public struct Readback: Codable, Sendable {
        public let ms: UInt64
        public let mode: Mode
    }
    public struct Report: Encodable, Sendable {
        public let format = "haptic.trigger-trial.v1"
        public let channel = "right"
        public let calibratedForce = false
        public let product: String
        public let action: PressAction
        public let modulusGPa, poisson: Double
        public let gain: Double
        public let normalizedStrengths: [Float]
        public let started: Date
        public fileprivate(set) var elapsedMS: UInt64 = 0
        public fileprivate(set) var samples = 0
        public fileprivate(set) var peakTravel = 0.0
        public fileprivate(set) var observedFeedback = false
        public fileprivate(set) var feedbackRequests = 0
        public fileprivate(set) var offRequests = 0
        public fileprivate(set) var fractures = 0
        public fileprivate(set) var events: [Event] = []
        public fileprivate(set) var ended: End?
        public fileprivate(set) var inputSource: Source = .direct
        public fileprivate(set) var inputs = [Input]()
        public fileprivate(set) var pressedEdges = 0
        public fileprivate(set) var releasedEdges = 0
        public fileprivate(set) var omittedInputs = 0
        public fileprivate(set) var queueHighWater = 0
        public fileprivate(set) var maxServiceGapMS: UInt64 = 0
        public fileprivate(set) var modeChanges = [Readback(ms:0,mode:.off)]
        public fileprivate(set) var requests = [Request]()
        public fileprivate(set) var lastReadbackMS: UInt64 = 0
        public fileprivate(set) var resetCheck: ResetCheck = .notNeeded
        public var observedRequests: Int { requests.filter { $0.observedAfterMS != nil }.count }
        public var currentMode: Mode { modeChanges.last?.mode ?? .off }
        public var verifiedOffTransition: Bool {
            requests.last?.mode == .off && requests.last?.observedAfterMS != nil && currentMode == .off
        }
    }

    public enum ResetCheck: String, Codable, Sendable {
        case notNeeded, waiting, offTransition, unconfirmed, disconnected
    }
    private let port: any TriggerPort
    private let depths: [Double]
    private let zones: [UInt8]
    private let force: Double
    private var director = hc_director()
    private var host = hc_press_host()
    // A crossing can produce an off event before the very first profile.
    // Track the command actually sent to this port independently of event counts.
    private var needsReset = false
    public private(set) var travel = 0.0
    public private(set) var report: Report

    public init(action: PressAction, materials: [SurfacePreset], gain: Double, port: any TriggerPort) throws {
        guard gain.isFinite, (0.1...1).contains(gain) else { throw StudioError("Use a gain between 10% and 100%.") }
        let table = try action.compile(materials)
        guard let material = materials.first(where:{ $0.id == action.material }) else { throw StudioError("Missing material.") }
        guard port.connected, port.ready, !port.feedbackObserved, (0...0.02).contains(port.position) else {
            throw StudioError("Release the right trigger and wait until its feedback is off.")
        }
        self.port = port
        force = table[9].forceN
        zones = table.map { UInt8($0.strength) }
        depths = action.depthTableM ?? []
        report = Report(product:port.product,action:action,modulusGPa:material.modulusGPa,poisson:material.poisson,gain:gain,
                        normalizedStrengths:zones.map { Float(Double($0) * gain / 8) },started:Date())
        hc_init(&director,789)
    }

    // Only the current trial can request output. No connection or automatic
    // restart is attempted if the same controller is later reconnected.
    public func tick(milliseconds now: UInt64) {
        sample(milliseconds:now,position:port.position,source:.direct)
    }

    func useBufferedInput() { report.inputSource = .buffered }

    func recordBatch(_ count:Int) { report.queueHighWater = max(count,report.queueHighWater) }

    func sample(milliseconds now:UInt64,position:Double,source:Source,
                inputElapsedMS:Double? = nil,reportedAgeMS:Double? = nil) {
        guard report.ended == nil else { return }
        guard now >= report.elapsedMS else { finish(.invalidInput); return }
        let gap = now-report.elapsedMS
        report.elapsedMS = now
        report.maxServiceGapMS = max(report.maxServiceGapMS,gap)
        guard port.connected else { finish(.disconnected); return }
        guard now < Self.durationMS else { finish(.timeout); return }
        guard gap <= Self.maximumGapMS else { finish(.interrupted); return }
        guard position.isFinite, (0...1).contains(position) else { finish(.invalidInput); return }
        let previous = travel
        travel = position <= 0.02 ? 0 : position
        report.samples += 1
        report.peakTravel = max(report.peakTravel,travel)
        if previous != travel {
            if previous == 0 { report.pressedEdges += 1 }
            if travel == 0 { report.releasedEdges += 1 }
            if report.inputs.count < Self.maximumRecordedChanges {
                report.inputs.append(Input(ms:now,travel:travel,source:source,
                                           inputElapsedMS:inputElapsedMS,reportedAgeMS:reportedAgeMS))
            } else { report.omittedInputs += 1 }
        }
        observeMode(at:now)

        let action = report.action
        // The callback accepts the report into this synchronous main-thread
        // bridge. A GameController command provides no delivery receipt.
        let result = depths.withUnsafeBufferPointer { table in
            hc_press_dispatch_tuned(&host,&director,now,travel,table.isEmpty ? nil : table.baseAddress,
                                    zones,force,action.yieldForceN ?? 0,action.onYield == .break ? 1:0,
                                    Self.intervalMS,Float(action.clickLevel),{ _,_,_ in 1 },nil)
        }
        guard result >= 0 else { finish(.invalidInput); return }
        if result & Int32(HC_PRESS_CURVE) != 0 {
            needsReset = true
            report.requests.append(Request(ms:now,mode:.feedback))
            report.feedbackRequests += 1
            port.feedback(report.normalizedStrengths)
            record("feedbackRequested")
        }
        if result & Int32(HC_PRESS_OFF) != 0, needsReset {
            needsReset = false
            report.requests.append(Request(ms:report.elapsedMS,mode:.off))
            report.offRequests += 1
            port.off()
            record("offRequested")
        }
        if result & Int32(HC_PRESS_CRACK) != 0 {
            report.fractures += 1
            record("yield")
        }
    }

    private func record(_ kind: String) {
        report.events.append(Event(ms:report.elapsedMS,travel:travel,kind:kind))
    }

    // A mode can predate the most recent request. Only a fresh matching
    // transition contributes a timing sample. Repeated polling is not an ack.
    private func observeMode(at now:UInt64) {
        guard now >= report.lastReadbackMS,port.connected else { return }
        report.lastReadbackMS = now
        let mode:Mode = port.feedbackObserved ? .feedback : (port.ready ? .off : .other)
        guard mode != report.currentMode else { return }
        report.modeChanges.append(Readback(ms:now,mode:mode))
        if let index = report.requests.indices.last,report.requests[index].mode == mode,
           report.requests[index].observedAfterMS == nil {
            report.requests[index].observedAfterMS = now-report.requests[index].ms
        }
        if mode == .feedback, report.feedbackRequests > 0, !report.observedFeedback {
            report.observedFeedback = true
            report.events.append(Event(ms:now,travel:travel,kind:"feedbackObserved"))
        }
    }

    func noteDisconnection() {
        if report.feedbackRequests > 0 { report.resetCheck = .disconnected }
    }

    func observeReset(at now:UInt64,complete:Bool) {
        guard report.ended != nil, report.feedbackRequests > 0 else { return }
        guard port.connected else { report.resetCheck = .disconnected; return }
        observeMode(at:now)
        if complete { report.resetCheck = report.verifiedOffTransition ? .offTransition : .unconfirmed }
        else { report.resetCheck = .waiting }
    }

    public func finish(_ reason: End = .stopped, milliseconds:UInt64? = nil) {
        guard report.ended == nil else { return }
        // Stop can run before a delayed watchdog tick. Include the time since
        // the last poll so replay never fills that gap with an assumed hold.
        let end = max(report.elapsedMS,milliseconds ?? report.elapsedMS)
        report.maxServiceGapMS = max(report.maxServiceGapMS,end-report.elapsedMS)
        report.elapsedMS = end
        report.ended = reason
        // An explicit stop bypasses the normal report interval. Attempt a
        // reset on the original port even if its transport has disappeared.
        if needsReset || (report.feedbackRequests > 0 && port.connected && port.feedbackObserved) {
            needsReset = false
            report.requests.append(Request(ms:report.elapsedMS,mode:.off))
            report.offRequests += 1
            port.off()
            record("resetRequested")
        }
        if report.feedbackRequests > 0 {
            report.resetCheck = reason == .disconnected ? .disconnected : .unconfirmed
        }
    }

    public func encodedReport() throws -> Data {
        guard report.ended != nil else { throw StudioError("Stop the test before saving the report.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.prettyPrinted,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }
}
