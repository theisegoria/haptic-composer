import Foundation
import HapticRuntime

/// A host-side ramp and release using the public C adapter and a dry transport.
/// The sender never resolves a device, plays audio or writes actuator data.
public struct PressSweep: Codable, Sendable {
    public struct Event: Codable, Sendable {
        public let milliseconds: Int
        public let travel, forceN: Double
        public let action: String
    }
    public let sampleHz, minimumIntervalMS, durationMS: Int
    public let transport: String
    public let events: [Event]
    public let reports, rejections, fractures, clicks: UInt64
    public let finalOff: Bool
}

public extension PressAction {
    func sweep(_ materials: [SurfacePreset]) throws -> PressSweep {
        try sweepDrive(materials).report
    }

    /// True when the reference sweep reaches the yield force of a breaking press.
    func breaks(_ materials: [SurfacePreset]) throws -> Bool {
        let end = try compile(materials)[9].forceN
        return onYield == .break && yieldForceN.map { end > $0 } ?? false
    }

    /// The sweep report with the director's interleaved drive, three frames per millisecond.
    internal func sweepDrive(_ materials: [SurfacePreset]) throws -> (report: PressSweep, samples: [Int8]) {
        let zones = try compile(materials)
        let end = zones[9].forceN
        let strengths = zones.map { UInt8($0.strength) }
        let depths = depthTableM ?? []
        var director = hc_director(), host = hc_press_host()
        hc_init(&director,789)
        var events = [PressSweep.Event]()
        var samples = [Int8](repeating:0,count:6)
        var drive = [Int8]()
        drive.reserveCapacity(2201*6)
        let interval = 50
        for t in 0...2200 {
            if t.isMultiple(of:128) { try Task.checkCancellation() }
            let travel = min(1,Double(min(t,max(0,2100-t)))/1000)
            let result = depths.withUnsafeBufferPointer { table in
                hc_press_dispatch_tuned(&host,&director,UInt64(t),travel,table.isEmpty ? nil:table.baseAddress,
                                        strengths,end,yieldForceN ?? 0,onYield == .break ? 1:0,UInt32(interval),
                                        Float(clickLevel),{ _,_,_ in 1 },nil)
            }
            guard result >= 0 else { throw StudioError("The host rejected these press inputs.") }
            if result != 0 {
                let force = forceFraction(at:travel)*end
                for (flag,name) in [(HC_PRESS_CURVE,"curve"),(HC_PRESS_OFF,"off"),
                                    (HC_PRESS_CRACK,"fracture"),(HC_PRESS_CLICK,"detent")] {
                    if result & Int32(flag) != 0 {
                        events.append(.init(milliseconds:t,travel:travel,forceN:force,action:name))
                    }
                }
            }
            hc_render(&director,&samples,3)
            drive.append(contentsOf:samples)
        }
        let report = PressSweep(sampleHz:1000,minimumIntervalMS:interval,durationMS:2200,
                     transport:"offline",events:events,reports:host.accepted,rejections:host.rejected,
                     fractures:host.fractures,clicks:host.clicks,
                     finalOff:host.state.active==0 && host.state.pending_off==0 && host.state.broken==0)
        return (report,drive)
    }
}
