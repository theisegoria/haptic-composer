import Foundation

public extension CalibrationSession {
    /// One independent comparison against the author's current document.
    struct Adjustment: Codable, Sendable, Equatable {
        public let axis: CalibrationPlan.Axis
        public let unit: String
        public let current, chosen: Double?
        public let blockedReason: String?
    }

    /// A press mismatch must not block an independent heartbeat choice, or vice versa.
    /// Never create a press, enable a state voice, or change a yield policy implicitly.
    func adjustments(for project: Project) throws -> [Adjustment] {
        let bench = project.bench
        try bench.validate()
        return try results().map { result in
            let current: Double?
            switch result.axis {
            case .materialForce: current = bench.press?.calibrationForceN
            case .yieldClick: current = bench.press?.clickLevel
            case .heartbeatCarrier: current = bench.states?.carrierHz
            case .pulseGap: current = bench.states?.gapFraction
            }
            let reason: String?
            if plan.mode == .rehearsal {
                reason = "Rehearsal choices cannot change a project."
            } else if result.chosen == nil {
                reason = "No preference from balanced votes."
            } else if let issue = try mismatch(result.axis, in: bench) {
                reason = issue
            } else {
                reason = current == result.chosen ? "Already set." : nil
            }
            return Adjustment(axis: result.axis, unit: result.unit, current: current,
                              chosen: result.chosen, blockedReason: reason)
        }
    }

    private func mismatch(_ axis: CalibrationPlan.Axis, in bench: Workbench) throws -> String? {
        switch axis {
        case .materialForce, .yieldClick:
            guard let press = bench.press else { return "Enable Material press in Mechanisms." }
            guard press.material == plan.material.id,
                  let material = bench.materials.first(where: { $0.id == press.material }),
                  material.modulusGPa == plan.material.modulusGPa,
                  material.poisson == plan.material.poisson else {
                return "Match the session material, modulus and Poisson’s ratio."
            }
            guard press.indenterRadiusM == plan.radiusM, press.travelToDepthM == plan.depthPerZoneM,
                  press.depthTableM == plan.depthTableM else {
                return "Match the session contact radius and travel."
            }
            if axis == .materialForce, press.onYield == .hold, let cap = press.yieldForceN,
               try cap < press.compile(bench.materials)[9].forceN {
                return "The hold threshold caps the curve used in the trial."
            }
            if axis == .yieldClick, try !press.breaks(bench.materials) {
                return "Use a breaking press with a reachable yield threshold."
            }
        case .heartbeatCarrier, .pulseGap:
            guard let states = bench.states else { return "Enable Continuous states in Bench." }
            guard states.bpm == plan.bpm else { return "Match the session heartbeat rate." }
        }
        return nil
    }
}
