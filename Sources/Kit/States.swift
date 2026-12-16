import HapticRuntime

enum StateVoice: String, Sendable { case heartbeat, breathing, proximity }

/// Editable proximity response, sampled at closeness 0, 25, 50, 75 and 100 percent
/// and interpolated linearly by the director. Neither table may decrease.
public struct ProximityCurve: Codable, Sendable, Equatable {
    public static let points = Int(HC_CURVE_POINTS)
    public static let rateRange = 0.25...12.0
    /// Pulses per second. The defaults sample the fixed mapping 0.5 + 5.5 c.
    public var rateHz = [0.5, 1.875, 3.25, 4.625, 6]
    /// Pulse strength before the state bus. The defaults sample strength c.
    public var strength = [0, 0.25, 0.5, 0.75, 1]

    public init() {}

    func validate() throws {
        func rising(_ values: [Double], _ range: ClosedRange<Double>) -> Bool {
            values.count == Self.points && values.allSatisfy(range.contains)
                && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
        }
        guard rising(rateHz, Self.rateRange), rising(strength, 0...1) else {
            throw StudioError("Use five nondecreasing proximity rates in 0.25–12 per second and strengths in 0–1.")
        }
    }

    private static func clamped(_ values: [Double], _ index: Int, _ value: Double,
                                _ range: ClosedRange<Double>) -> [Double] {
        guard values.count == points, values.indices.contains(index), value.isFinite else { return values }
        var next = values
        let low = index > 0 ? values[index-1] : range.lowerBound
        let high = index < points-1 ? values[index+1] : range.upperBound
        next[index] = min(high, max(low, value))
        return next
    }

    /// Editing keeps a point between its neighbours so the table stays monotone.
    public mutating func setRate(_ value: Double, at index: Int) {
        rateHz = Self.clamped(rateHz, index, value, Self.rateRange)
    }

    public mutating func setStrength(_ value: Double, at index: Int) {
        strength = Self.clamped(strength, index, value, 0...1)
    }

    private static func sample(_ values: [Double], _ closeness: Double) -> Double {
        guard values.count == points else { return 0 }
        let x = min(1, max(0, closeness)) * Double(points-1)
        let i = min(points-2, Int(x))
        return values[i] + (values[i+1]-values[i]) * (x-Double(i))
    }

    /// Display values for the editor. The director evaluates in single precision.
    public func rate(at closeness: Double) -> Double { Self.sample(rateHz, closeness) }
    public func strength(at closeness: Double) -> Double { Self.sample(strength, closeness) }

    func apply(_ director: inout hc_director) -> Bool {
        guard rateHz.count == Self.points, strength.count == Self.points else { return false }
        return hc_director_proximity_curve(&director, rateHz.map { Float($0) }, strength.map { Float($0) }) == 1
    }
}

/// A finite preview of a host-driven state mix. Levels are device control values.
public struct StateMix: Codable, Sendable, Equatable {
    public var duration = 4.0
    public var bpm = 90.0
    public var heartbeat = 0.6
    public var irregularity = 0.0
    public var breaths = 18.0
    public var depth = 0.22
    public var closeness = 0.35
    public var bearing = 0.0
    public var gain = 0.7
    public var duckDB = 6.0
    public var duckMS = 150.0
    /// Absent for the fixed mapping, which keeps earlier documents and exports unchanged.
    public var proximityCurve: ProximityCurve?
    /// Omit defaults on disk to preserve the original v2 project encoding.
    private var heartbeatCarrierHz: Double?
    private var pulseGapFraction: Double?
    public static let defaultCarrierHz = 48.0
    public static let defaultGap = 0.21
    public static let carrierRange = 40.0...60.0
    public static let gapRange = 0.15...0.35
    public var carrierHz: Double {
        get { heartbeatCarrierHz ?? Self.defaultCarrierHz }
        set { heartbeatCarrierHz = newValue == Self.defaultCarrierHz ? nil : newValue }
    }
    public var gapFraction: Double {
        get { pulseGapFraction ?? Self.defaultGap }
        set { pulseGapFraction = newValue == Self.defaultGap ? nil : newValue }
    }

    public init() {}

    func validate() throws {
        guard Self.carrierRange.contains(carrierHz), Self.gapRange.contains(gapFraction) else {
            throw StudioError("Use a heartbeat carrier of 40–60 Hz and a pulse gap of 0.15–0.35 beats.")
        }
        guard (0.1...60).contains(duration), (30...220).contains(bpm),
              (0...1).contains(heartbeat), (0...0.25).contains(irregularity),
              (4...60).contains(breaths), (0...1).contains(depth),
              (0...1).contains(closeness), (-1...1).contains(bearing),
              (0...1).contains(gain), (0...30).contains(duckDB),
              (0...1000).contains(duckMS) else { throw StudioError("Invalid state mix parameters.") }
        try proximityCurve?.validate()
    }

    func configure(_ director: inout hc_director, master: Double) throws {
        guard hc_gain(&director, UInt32(HC_STATE), Float(gain * master)) == 1,
              hc_state_duck(&director, Float(duckDB), Float(duckMS)) == 1,
              proximityCurve?.apply(&director) ?? true else {
            throw StudioError("The state mix could not be configured.")
        }
    }

    func events(at frame: Int, only: StateVoice?, releasing: Bool) -> [hc_timed_event] {
        func strength(_ kind: StateVoice, _ value: Double) -> Float {
            !releasing && (only == nil || only == kind) ? Float(value) : 0
        }
        func event(_ kind: Int, _ rate: Double, _ level: Float, jitter: Double = 0, pan: Double = 0) -> hc_timed_event {
            var entry = hc_timed_event()
            entry.frame = UInt32(frame)
            entry.event.type = UInt32(HC_EVENT_STATE)
            entry.event.state = hc_state_event(kind: UInt32(kind), rate: Float(rate), strength: level,
                                               jitter: releasing ? 0 : Float(jitter), pan: releasing ? 0 : Float(pan))
            return entry
        }
        return [
            event(HC_HEARTBEAT, bpm, strength(.heartbeat, heartbeat), jitter: irregularity),
            event(HC_BREATH, breaths, strength(.breathing, depth)),
            event(HC_PROXIMITY, closeness, strength(.proximity, 1), pan: bearing)
        ]
    }
}
