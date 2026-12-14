import Foundation

extension DeviceReview {
    /// The ten design positions are the same 0/9 ... 9/9 positions as the
    /// press editor. Values describe recorded travel, never force or latency.
    public struct TravelZone: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let requestedResistance: Double
        public let samples: Int
        public let meanFinger, meanArm, meanDifference, peakAbsoluteDifference: Double?
    }

    public struct TravelSweep: Codable, Sendable, Equatable {
        public let id: UUID
        public let clipName, clipSHA256, side, controllerModel, effectType: String
        public let triggerGain: Double
        public let sampleCount: Int
        public let spanSeconds, longestGapSeconds, peakAbsoluteDifference: Double
        public let zones: [TravelZone]
        public var coveredZones: Int { zones.filter { $0.samples > 0 }.count }
    }

    public struct TravelReport: Codable, Sendable, Equatable {
        public let captureID: UUID
        public let phoneModel, systemVersion: String
        public let sweeps: [TravelSweep]
    }

    /// Input is already range-checked by read(_:). Assign samples to the nearest
    /// design position. Preserve gaps instead of interpolating unobserved zones.
    static func travel(_ sweep: Sweep) -> TravelSweep {
        struct Bin {
            var count = 0
            var finger = 0.0, arm = 0.0, peak = 0.0
        }
        var bins = Array(repeating:Bin(),count:10)
        var previous = 0.0, gap = 0.0
        let first = sweep.samples.first?.time ?? 0
        for (index,sample) in sweep.samples.enumerated() {
            let zone = Int((sample.value * 9).rounded())
            bins[zone].count += 1
            bins[zone].finger += sample.value
            bins[zone].arm += sample.armPosition
            bins[zone].peak = max(bins[zone].peak,abs(sample.value - sample.armPosition))
            if index > 0 { gap = max(gap,sample.time - previous) }
            previous = sample.time
        }
        let zones = bins.enumerated().map { index, bin in
            func mean(_ total:Double) -> Double? { bin.count == 0 ? nil : total / Double(bin.count) }
            return TravelZone(id:index,requestedResistance:sweep.designedResistance[index],
                              samples:bin.count,meanFinger:mean(bin.finger),meanArm:mean(bin.arm),
                              meanDifference:mean(bin.finger - bin.arm),
                              peakAbsoluteDifference:bin.count == 0 ? nil : bin.peak)
        }
        return TravelSweep(id:sweep.id,clipName:sweep.clipName,clipSHA256:sweep.clipSHA256,
                           side:sweep.side,controllerModel:sweep.controllerModel,effectType:sweep.effectType,
                           triggerGain:sweep.triggerGain,sampleCount:sweep.samples.count,
                           spanSeconds:previous-first,longestGapSeconds:gap,
                           peakAbsoluteDifference:bins.map(\.peak).max() ?? 0,zones:zones)
    }

    /// Read the validated bundle without opening a controller or a benchmark history.
    public static func inspect(_ bundle: URL) throws -> TravelReport {
        let review = try read(bundle)
        let sorted = review.sweeps.sorted { ($0.startedAt,$0.id.uuidString) < ($1.startedAt,$1.id.uuidString) }
        return TravelReport(captureID:review.manifest.captureId,phoneModel:review.manifest.device.model,
                            systemVersion:review.manifest.device.systemVersion,sweeps:sorted.map(travel))
    }

    public static let inspectionUsage = "  \(Studio.cli) inspect-review <bundle.\(fileExtension)> [--json]"

    public static func inspectCommand(_ arguments:[String]) throws -> String {
        guard arguments.count == 1 || (arguments.count == 2 && arguments[1] == "--json"),
              let bundle = arguments.first, !bundle.hasPrefix("--") else { throw StudioError(inspectionUsage) }
        let report = try inspect(URL(fileURLWithPath:bundle))
        if arguments.count == 2 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            return String(decoding:try encoder.encode(report),as:UTF8.self)
        }
        let label = report.sweeps.count == 1 ? "trigger sweep" : "trigger sweeps"
        var lines = ["\(report.sweeps.count) \(label) · \(report.phoneModel) · iOS \(report.systemVersion)",
                     "Travel is normalized. Difference = finger minus arm. Empty zones have no samples."]
        func number(_ value:Double?) -> String { value.map { String(format:"%.4f",$0) } ?? "—" }
        for sweep in report.sweeps {
            lines.append("\(sweep.clipName) · \(sweep.controllerModel) · \(sweep.side) · gain \(number(sweep.triggerGain))")
            lines.append("\(sweep.coveredZones)/10 zones · \(sweep.sampleCount) samples · longest gap \(number(sweep.longestGapSeconds)) s")
            lines.append("Zone\tDesign\tSamples\tFinger\tArm\tDifference\tPeak absolute difference")
            for zone in sweep.zones {
                lines.append([String(zone.id),number(zone.requestedResistance),String(zone.samples),
                              number(zone.meanFinger),number(zone.meanArm),number(zone.meanDifference),
                              number(zone.peakAbsoluteDifference)].joined(separator:"\t"))
            }
        }
        return lines.joined(separator:"\n")
    }
}
