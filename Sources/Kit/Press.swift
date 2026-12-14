import Foundation
import HapticRuntime

public struct PressAction: Codable, Equatable, Sendable {
    public enum Response: String, Codable, Sendable { case hold, `break` }
    public struct Zone: Codable, Identifiable, Sendable {
        public let id: Int
        public let depthM: Double
        public let forceN: Double
        public let requested: Double
        public let strength: Int
        public let residual: Double
    }

    public private(set) var kind = "press"
    public var material: String
    public var indenterRadiusM = 0.005
    private enum Travel: Codable, Sendable, Equatable {
        case step(Double)
        case table([Double])

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let step = try? value.decode(Double.self) { self = .step(step) }
            else { self = .table(try value.decode([Double].self)) }
        }
        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .step(let step): try value.encode(step)
            case .table(let depths): try value.encode(depths)
            }
        }
    }
    private enum CodingKeys: String, CodingKey {
        case kind, material, indenterRadiusM, calibrationForceN, yieldForceN, onYield, yieldClickLevel
        case travel = "travelToDepthM"
    }
    private var travel: Travel = .step(0.000020)
    /// Scalar step, or the average step for a table. Setting it selects linear travel.
    public var travelToDepthM: Double {
        get {
            switch travel {
            case .step(let x): return x
            case .table(let values): return (values.last ?? 0)/9
            }
        }
        set { travel = .step(newValue) }
    }
    public var depthTableM: [Double]? {
        get { if case .table(let depths) = travel { return depths }; return nil }
        set { travel = newValue.map(Travel.table) ?? .step(travelToDepthM) }
    }
    public var depthsM: [Double] {
        depthTableM ?? (0..<10).map { Double($0)*travelToDepthM }
    }
    public func forceFraction(at position: Double) -> Double {
        guard let table = depthTableM else { return hc_press_fraction(position,nil) }
        guard table.count == 10 else { return -1 }
        return hc_press_fraction(position,table)
    }
    public var calibrationForceN = 3000.0
    public var yieldForceN: Double?
    public var onYield = Response.break
    /// Only the detent of a breaking press changes. The static trigger curve is independent.
    private var yieldClickLevel: Double?
    public static let defaultClick = 0.45
    public static let clickRange = 0.01...1.0
    public var clickLevel: Double {
        get { yieldClickLevel ?? Self.defaultClick }
        set { yieldClickLevel = newValue == Self.defaultClick ? nil : newValue }
    }

    public init(material: String) { self.material = material }

    public func compile(_ materials: [SurfacePreset]) throws -> [Zone] {
        guard kind == "press", let m = materials.first(where: { $0.id == material }) else {
            throw StudioError("Unknown press action or material: \(material).")
        }
        guard (0.001...1000).contains(m.modulusGPa) else { throw StudioError("Invalid modulusGPa for \(material).") }
        guard (0...0.499).contains(m.poisson) else { throw StudioError("Invalid poisson for \(material).") }
        let depths = depthsM
        guard depths.count == 10, depths.first == 0, forceFraction(at:1)==1,
              (1e-9...0.01).contains(travelToDepthM) else {
            throw StudioError("Use ten nondecreasing depths starting at zero, with a positive final depth up to 90 mm.")
        }
        guard Self.clickRange.contains(clickLevel) else {
            throw StudioError("Use a yield click level from 0.01 to 1.")
        }
        guard (0.0001...1).contains(indenterRadiusM),
              (0.001...1e9).contains(calibrationForceN),
              yieldForceN.map({ (0.001...1e9).contains($0) }) ?? true else {
            throw StudioError("Check the press radius, travel, calibration and yield force.")
        }
        let coefficient = 4 * (m.modulusGPa * 1e9) * sqrt(indenterRadiusM) / (3 * (1 - m.poisson*m.poisson))
        return (0..<10).map { i in
            let depth = depths[i]
            let force = coefficient * depth * sqrt(depth)
            let resistance = onYield == .hold ? min(force, yieldForceN ?? force) : force
            let requested = min(8, 8 * resistance / calibrationForceN)
            let strength = max(1, Int(requested.rounded()))
            return Zone(id: i, depthM: depth, forceN: force, requested: requested,
                        strength: strength, residual: Double(strength) - requested)
        }
    }
}
