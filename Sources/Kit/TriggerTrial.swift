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
    public static let durationMS: UInt64 = 12_000
    public static let intervalMS: UInt32 = 50
    public static let maximumGapMS: UInt64 = 250
    public enum End: String, Codable, Sendable {
        case stopped, timeout, inactive, disconnected, interrupted, invalidInput, settingsChanged
    }
    public struct Event: Encodable, Sendable {
        public let ms: UInt64
        public let travel: Double
        public let kind: String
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
        guard port.connected, port.ready, (0...0.02).contains(port.position) else {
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
        guard report.ended == nil else { return }
        guard port.connected else { finish(.disconnected); return }
        guard now >= report.elapsedMS else { finish(.invalidInput); return }
        let gap = now - report.elapsedMS
        report.elapsedMS = now
        guard now < Self.durationMS else { finish(.timeout); return }
        guard gap <= Self.maximumGapMS else { finish(.interrupted); return }
        let position = port.position
        guard position.isFinite, (0...1).contains(position) else { finish(.invalidInput); return }
        travel = position <= 0.02 ? 0 : position
        report.samples += 1
        report.peakTravel = max(report.peakTravel,travel)
        if port.feedbackObserved, !report.observedFeedback, report.feedbackRequests > 0 {
            report.observedFeedback = true
            record("feedbackObserved")
        }

        let action = report.action
        // The callback accepts the report into this synchronous main-thread
        // bridge. A GameController command provides no delivery receipt.
        let result = depths.withUnsafeBufferPointer { table in
            hc_press_dispatch(&host,&director,now,travel,table.isEmpty ? nil : table.baseAddress,
                              zones,force,action.yieldForceN ?? 0,action.onYield == .break ? 1:0,
                              Self.intervalMS,{ _,_,_ in 1 },nil)
        }
        guard result >= 0 else { finish(.invalidInput); return }
        if result & Int32(HC_PRESS_CURVE) != 0 {
            needsReset = true
            port.feedback(report.normalizedStrengths)
            report.feedbackRequests += 1
            record("feedbackRequested")
        }
        if result & Int32(HC_PRESS_OFF) != 0, needsReset {
            needsReset = false
            port.off()
            report.offRequests += 1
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

    public func finish(_ reason: End = .stopped) {
        guard report.ended == nil else { return }
        report.ended = reason
        // An explicit stop bypasses the normal report interval. Attempt a
        // reset on the original port even if its transport has disappeared.
        if needsReset {
            needsReset = false
            port.off()
            report.offRequests += 1
            record("resetRequested")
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
