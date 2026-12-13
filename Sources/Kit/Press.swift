import Foundation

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
    public var travelToDepthM = 0.000020
    public var calibrationForceN = 3000.0
    public var yieldForceN: Double?
    public var onYield = Response.break

    public init(material: String) { self.material = material }

    public func compile(_ materials: [SurfacePreset]) throws -> [Zone] {
        guard kind == "press", let m = materials.first(where: { $0.id == material }) else {
            throw StudioError("Unknown press action or material: \(material).")
        }
        guard (0.001...1000).contains(m.modulusGPa) else { throw StudioError("Invalid modulusGPa for \(material).") }
        guard (0...0.499).contains(m.poisson) else { throw StudioError("Invalid poisson for \(material).") }
        guard (0.0001...1).contains(indenterRadiusM), (1e-9...0.01).contains(travelToDepthM),
              (0.001...1e9).contains(calibrationForceN),
              yieldForceN.map({ (0.001...1e9).contains($0) }) ?? true else {
            throw StudioError("Check the press radius, travel, calibration and yield force.")
        }
        let coefficient = 4 * (m.modulusGPa * 1e9) * sqrt(indenterRadiusM) / (3 * (1 - m.poisson*m.poisson))
        return (0..<10).map { i in
            let depth = Double(i) * travelToDepthM
            let force = coefficient * depth * sqrt(depth)
            let resistance = onYield == .hold ? min(force, yieldForceN ?? force) : force
            let requested = min(8, 8 * resistance / calibrationForceN)
            let strength = max(1, Int(requested.rounded()))
            return Zone(id: i, depthM: depth, forceN: force, requested: requested,
                        strength: strength, residual: Double(strength) - requested)
        }
    }
}
