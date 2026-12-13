import Foundation
import HapticRuntime

/// Immutable comparison recipe. Never captures the event stream, file URLs,
/// controller identifiers or health data. The schedule is derived locally.
public struct CalibrationPlan: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable { case rehearsal, operatorReported }
    public enum Axis: String, Codable, Sendable, CaseIterable {
        case materialForce, yieldClick, heartbeatCarrier, pulseGap
        public var label: String {
            switch self {
            case .materialForce: "Material resistance"
            case .yieldClick: "Yield click"
            case .heartbeatCarrier: "Heartbeat carrier"
            case .pulseGap: "Pulse gap"
            }
        }
        var unit: String {
            switch self {
            case .materialForce: "N"
            case .yieldClick: "level"
            case .heartbeatCarrier: "Hz"
            case .pulseGap: "beat fraction"
            }
        }
        var suffix: String { self == .materialForce ? "tactiletrigger" : "s8" }
    }

    struct Pair: Sendable, Equatable {
        let axis: Axis
        let highFirst: Bool
    }

    public let schemaVersion: Int
    public let mode: Mode
    public let controllerModel: String?
    public let createdAt: Date
    public let seed: UInt32
    public let repetitions: Int
    public let material: SurfacePreset
    public let radiusM, depthPerZoneM, bpm: Double
    public let depthTableM: [Double]?
    let sessionID: UUID

    public init(project: Project, material id: String? = nil, mode: Mode = .rehearsal,
                model: String? = nil, seed: UInt32, repetitions: Int = 4) throws {
        let b = project.bench
        try b.validate()
        let name = id ?? b.press?.material ?? b.b
        guard let surface = b.materials.first(where:{ $0.id == name }) else {
            throw StudioError("Choose a known material.")
        }
        let press = b.press ?? PressAction(material:name)
        depthTableM = press.depthTableM
        schemaVersion = depthTableM == nil ? 1:2
        sessionID = UUID()
        self.mode = mode
        controllerModel = model?.trimmingCharacters(in:.whitespacesAndNewlines)
        self.seed = seed
        self.repetitions = repetitions
        createdAt = Date(timeIntervalSince1970:Date().timeIntervalSince1970.rounded(.down))
        material = surface
        radiusM = press.indenterRadiusM
        depthPerZoneM = press.travelToDepthM
        bpm = b.states?.bpm ?? 90
        try validate()
    }

    func validate() throws {
        guard schemaVersion == (depthTableM == nil ? 1:2),
              depthTableM.map({ ($0.last ?? 0)/9 == depthPerZoneM }) ?? true, [2,4,6,8].contains(repetitions), (30...220).contains(bpm),
              createdAt.timeIntervalSince1970 > 0, createdAt.timeIntervalSinceNow <= 60 else {
            throw StudioError("Invalid calibration plan. Use two, four, six or eight pairs per comparison.")
        }
        if mode == .operatorReported {
            guard let model = controllerModel, (2...80).contains(model.count),
                  model.trimmingCharacters(in:.whitespacesAndNewlines) == model,
                  model.rangeOfCharacter(from:.controlCharacters) == nil,
                  !model.contains("/"), !model.contains("\\"), !model.contains("@") else {
                throw StudioError("Enter a controller model without a name, address or file path.")
            }
        } else if controllerModel != nil {
            throw StudioError("Rehearsal cannot contain a controller model.")
        }
        var bench = Workbench()
        bench.materials = [material]
        bench.a = material.id
        bench.b = material.id
        try bench.validate()
        _ = try forceValues()
    }

    /// One shuffled permutation of all four axes per block. Independently
    /// permute a half-low-first, half-high-first array for every axis.
    var schedule: [Pair] {
        var state = UInt64(seed)
        func shuffle<T>(_ original: [T]) -> [T] {
            var order = original
            for i in (1..<order.count).reversed() {
                state &+= 0x9e3779b97f4a7c15
                var v = state
                v = (v ^ (v>>30)) &* 0xbf58476d1ce4e5b9
                v = (v ^ (v>>27)) &* 0x94d049bb133111eb
                v ^= v>>31
                order.swapAt(i,Int(v % UInt64(i+1)))
            }
            return order
        }
        let axes = Axis.allCases
        let orders = axes.map { _ in shuffle((0..<repetitions).map { $0 < repetitions/2 }) }
        var output = [Pair]()
        for block in 0..<repetitions {
            for i in shuffle(Array(axes.indices)) {
                output.append(Pair(axis:axes[i],highFirst:orders[i][block]))
            }
        }
        return output
    }

    private func press(_ scale: Double) -> PressAction {
        var p = PressAction(material:material.id)
        p.indenterRadiusM = radiusM
        p.travelToDepthM = depthPerZoneM
        if let depthTableM { p.depthTableM = depthTableM }
        p.calibrationForceN = scale
        return p
    }

    /// Scale to the material's last zone to prevent silent or saturated pairs
    /// on very soft or very stiff materials. Reject indistinguishable trials.
    private func forceValues() throws -> (Double,Double) {
        let peak = try press(1).compile([material])[9].forceN
        let lo = peak * 0.75, hi = peak * 1.5
        let a = try press(lo).compile([material]).map(\.strength)
        let b = try press(hi).compile([material]).map(\.strength)
        guard a != b else { throw StudioError("The two press settings quantise to the same curve.") }
        return (lo,hi)
    }

    func value(_ axis: Axis, high: Bool) throws -> Double {
        switch axis {
        case .materialForce:
            let values = try forceValues()
            return high ? values.1 : values.0
        case .yieldClick: return high ? 0.65 : 0.25
        case .heartbeatCarrier: return high ? 58 : 42
        case .pulseGap: return high ? 0.28 : 0.16
        }
    }

    /// Controller-facing bytes only. The session never opens or drives a device.
    func stimulus(_ axis: Axis, high: Bool) throws -> Data {
        let choice = try value(axis,high:high)
        if axis == .materialForce {
            var p = Project()
            var b = p.bench
            b.materials.removeAll { $0.id == material.id }
            b.materials.append(material)
            b.press = press(choice)
            p.bench = b
            return try Engine.trigger(p,title:"Press")
        }
        var d = hc_director()
        hc_init(&d,789)
        if axis == .yieldClick {
            var state = hc_press_state()
            let curve = try press(try forceValues().1).compile([material])
            let strengths = curve.map { UInt8($0.strength) }
            let peak = curve[9].forceN
            _ = hc_press_update(&state,0,0,strengths,peak,peak/2,1,50)
            let event = hc_press_update(&state,100,1,strengths,peak,peak/2,1,50)
            guard event & Int32(HC_PRESS_CLICK) != 0, hc_fire_yield_click(&d,Float(choice)) == 1 else {
                throw StudioError("The yield trial did not produce a click.")
            }
            var bytes = [Int8](repeating:0,count:1800)
            bytes.withUnsafeMutableBufferPointer { data in
                hc_render(&d,data.baseAddress!+600,600)
            }
            return Data(bytes.map(UInt8.init(bitPattern:)))
        }
        let hz = axis == .heartbeatCarrier ? choice : 48
        let gap = axis == .pulseGap ? choice : 0.21
        let frames = 12000
        var bytes = [Int8](repeating:0,count:2*frames)
        guard hc_gain(&d,UInt32(HC_STATE),0.7) == 1,
              hc_director_post_state(&d,UInt32(HC_HEARTBEAT),Float(bpm),0.6,0,0) == 1,
              hc_render_pulses(&d,&bytes,nil,UInt32(frames-15),Float(hz),gap) == 1,
              hc_director_post_state(&d,UInt32(HC_HEARTBEAT),Float(bpm),0,0,0) == 1 else {
            throw StudioError("Could not prepare heartbeat comparison.")
        }
        bytes.withUnsafeMutableBufferPointer { data in
            _ = hc_render_pulses(&d,data.baseAddress!+2*(frames-15),nil,15,Float(hz),gap)
        }
        return Data(bytes.map(UInt8.init(bitPattern:)))
    }
}
