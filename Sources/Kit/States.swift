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

    func start(_ director: inout hc_director, master: Double, only: StateVoice? = nil) throws {
        func strength(_ kind: StateVoice, _ value: Double) -> Float {
            only == nil || only == kind ? Float(value) : 0
        }
        guard hc_gain(&director, UInt32(HC_STATE), Float(gain * master)) == 1,
              hc_state_duck(&director, Float(duckDB), Float(duckMS)) == 1,
              proximityCurve?.apply(&director) ?? true,
              hc_director_post_state(&director, UInt32(HC_HEARTBEAT), Float(bpm), strength(.heartbeat,heartbeat),
                                     Float(irregularity), 0) == 1,
              hc_director_post_state(&director, UInt32(HC_BREATH), Float(breaths), strength(.breathing,depth), 0, 0) == 1,
              hc_director_post_state(&director, UInt32(HC_PROXIMITY), Float(closeness), strength(.proximity,1),
                                     0, Float(bearing)) == 1 else {
            throw StudioError("The state mix could not be queued.")
        }
    }

    func stop(_ director: inout hc_director) {
        // There are no other producers while rendering an offline bench.
        hc_director_post_state(&director, UInt32(HC_HEARTBEAT), Float(bpm), 0, 0, 0)
        hc_director_post_state(&director, UInt32(HC_BREATH), Float(breaths), 0, 0, 0)
        hc_director_post_state(&director, UInt32(HC_PROXIMITY), Float(closeness), 0, 0, 0)
    }
}
