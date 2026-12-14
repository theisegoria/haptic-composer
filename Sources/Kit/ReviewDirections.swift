import Foundation
import CryptoKit

extension DeviceReview {
    public struct DirectionOffsets: Codable, Sendable, Equatable {
        public let samples: Int
        public let meanDifference, peakAbsoluteDifference: Double?
    }

    public struct DirectionZone: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let pull, release, hold, unknown: DirectionOffsets
        public let pullMinusRelease: Double?
    }

    public struct DirectionReport: Codable, Sendable, Equatable {
        public let gapLimitSeconds: Double
        public let gaps, duplicateTimes, pairedZones: Int
        public let zones: [DirectionZone]

        var table: String {
            func value(_ x: Double?) -> String { x.map { String(format:"%.4f",$0) } ?? "—" }
            var lines = [
                "Recorded travel · \(pairedZones)/10 zones with both directions · gaps over 100 ms = \(gaps) · repeated timestamps = \(duplicateTimes)",
                "Unknown includes the first sample and samples after a gap or repeated timestamp. Differences are travel, never force or latency.",
                "Zone\tPull n\tPull mean\tRelease n\tRelease mean\tPull − release\tHold n\tUnknown n"
            ]
            for zone in zones {
                lines.append([String(zone.id),String(zone.pull.samples),value(zone.pull.meanDifference),
                              String(zone.release.samples),value(zone.release.meanDifference),
                              value(zone.pullMinusRelease),String(zone.hold.samples),
                              String(zone.unknown.samples)].joined(separator:"\t"))
            }
            return lines.joined(separator:"\n")
        }
    }

    /// Direction belongs to the arriving sample. Use consecutive finger positions,
    /// never the arm offset, to decide whether the operator was pulling or releasing.
    static func directionReport(_ sweep: Sweep) -> DirectionReport {
        struct Accumulator {
            var count = 0, sum = 0.0, peak = 0.0
            mutating func record(_ value: Double) {
                count += 1
                sum += value
                peak = max(peak,abs(value))
            }
            var offsets: DirectionOffsets {
                DirectionOffsets(samples:count,meanDifference:count == 0 ? nil : sum/Double(count),
                                 peakAbsoluteDifference:count == 0 ? nil : peak)
            }
        }
        struct Bin {
            var pull = Accumulator(), release = Accumulator(), hold = Accumulator(), unknown = Accumulator()
        }
        let limit = 0.1
        var bins = Array(repeating:Bin(),count:10)
        var gaps = 0, duplicates = 0
        var previous: Sweep.Sample?
        for sample in sweep.samples {
            defer { previous = sample }
            let i = Int((sample.value * 9).rounded())
            let offset = sample.value - sample.armPosition
            guard let previous else {
                bins[i].unknown.record(offset)
                continue
            }
            if sample.time == previous.time {
                duplicates += 1
                bins[i].unknown.record(offset)
            } else if sample.time > previous.time + limit {
                gaps += 1
                bins[i].unknown.record(offset)
            } else if sample.value > previous.value {
                bins[i].pull.record(offset)
            } else if sample.value < previous.value {
                bins[i].release.record(offset)
            } else {
                bins[i].hold.record(offset)
            }
        }
        let zones = bins.enumerated().map { id, bin in
            let pull = bin.pull.offsets, release = bin.release.offsets
            let delta = pull.meanDifference.flatMap { p in release.meanDifference.map { p - $0 } }
            return DirectionZone(id:id,pull:pull,release:release,hold:bin.hold.offsets,
                                 unknown:bin.unknown.offsets,pullMinusRelease:delta)
        }
        return DirectionReport(gapLimitSeconds:limit,gaps:gaps,duplicateTimes:duplicates,
                               pairedZones:zones.filter { $0.pullMinusRelease != nil }.count,zones:zones)
    }

    /// Static pre-gain settings exported by the project. A hash match concerns the
    /// exact clip bytes only. It cannot authenticate a sweep or identify a device.
    public struct PredictedPress: Codable, Sendable, Equatable {
        public enum ClipMatch: String, Sendable { case matches, differs, unavailable }
        public let fullResistanceN: Double
        public let strengths: [Int]
        public let triggerSHA256: String

        public func match(_ sweep: TravelSweep) -> ClipMatch {
            guard !sweep.clipSHA256.isEmpty else { return .unavailable }
            return sweep.clipSHA256 == triggerSHA256 ? .matches : .differs
        }
    }

    public struct PressComparison: Codable, Sendable, Equatable {
        public let material: String
        public let current: PredictedPress
        public let sessionMode: CalibrationPlan.Mode?
        public let preferences: [CalibrationSession.Adjustment]?
        public let proposed: PredictedPress?
        public let changedZones: [Int]?

        var summary: String {
            var lines = [
                "Predicted right trigger · \(material) · static strengths 1–8 before gain. No controller output or changes.",
                "Current project · \(current.fullResistanceN) N · \(current.strengths)",
                "Current trigger SHA-256 · \(current.triggerSHA256)"
            ]
            if let preferences, let sessionMode {
                lines.append("Saved session · \(sessionMode.rawValue) · reviewed separately from the sweep")
                lines.append("Setting\tCurrent\tSaved\tUnit\tStatus")
                for row in preferences {
                    lines.append([row.axis.label,row.current.map { String($0) } ?? "—",
                                  row.chosen.map { String($0) } ?? "—",row.unit,
                                  row.blockedReason ?? "Available"].joined(separator:"\t"))
                }
            }
            if let proposed, let changedZones {
                lines.append("With saved material preference · \(proposed.fullResistanceN) N · \(proposed.strengths)")
                lines.append("Changed zone indices · \(changedZones)")
            }
            return lines.joined(separator:"\n")
        }
    }

    /// The comparison is read-only. Use the same checks and exact export format
    /// as the actual Apply and Compile operations. Do not expose a partial trial.
    public static func comparePress(_ project: Project, session: URL? = nil) throws -> PressComparison {
        guard let material = project.bench.press?.material else {
            throw StudioError("Enable Material press in Mechanisms.")
        }
        func predicted(_ target: Project) throws -> PredictedPress {
            try target.bench.validate()
            guard let action = target.bench.press else {
                throw StudioError("Enable Material press in Mechanisms.")
            }
            let digest = SHA256.hash(data:try Engine.trigger(target))
            return PredictedPress(fullResistanceN:action.calibrationForceN,
                                  strengths:try action.compile(target.bench.materials).map(\.strength),
                                  triggerSHA256:digest.map { String(format:"%02x",$0) }.joined())
        }
        let current = try predicted(project)
        let run = try session.map { try CalibrationSession(opening:$0) }
        let rows = try run?.adjustments(for:project)
        var proposed: PredictedPress?
        if let run, let force = rows?.first(where:{ $0.axis == .materialForce }), force.blockedReason == nil {
            proposed = try predicted(run.applying([.materialForce],to:project))
        }
        let changes = proposed.map { result in
            current.strengths.indices.filter { current.strengths[$0] != result.strengths[$0] }
        }
        return PressComparison(material:material,current:current,
                               sessionMode:run?.plan.mode,preferences:rows,proposed:proposed,changedZones:changes)
    }
}
