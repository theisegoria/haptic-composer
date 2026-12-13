import HapticRuntime

enum StateVoice: String, Sendable { case heartbeat, breathing, proximity }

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

    public init() {}

    func validate() throws {
        guard (0.1...60).contains(duration), (30...220).contains(bpm),
              (0...1).contains(heartbeat), (0...0.25).contains(irregularity),
              (4...60).contains(breaths), (0...1).contains(depth),
              (0...1).contains(closeness), (-1...1).contains(bearing),
              (0...1).contains(gain), (0...30).contains(duckDB),
              (0...1000).contains(duckMS) else { throw StudioError("Invalid state mix parameters.") }
    }

    func start(_ director: inout hc_director, master: Double, only: StateVoice? = nil) throws {
        func strength(_ kind: StateVoice, _ value: Double) -> Float {
            only == nil || only == kind ? Float(value) : 0
        }
        guard hc_gain(&director, UInt32(HC_STATE), Float(gain * master)) == 1,
              hc_state_duck(&director, Float(duckDB), Float(duckMS)) == 1,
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
