import Foundation
import Testing
import HapticRuntime
@testable import StudioKit

@Test func pressForceAndMonotonicStrength() throws {
    var previous = Array(repeating: 0, count: 10)
    for surface in SurfacePreset.stock.sorted(by: { $0.modulusGPa < $1.modulusGPa }) {
        let action = PressAction(material: surface.id)
        let zones = try action.compile([surface])
        #expect(zones.count == 10)
        for zone in zones {
            let modulus = surface.modulusGPa * 1e9 / (1 - pow(surface.poisson, 2))
            let ref = (4.0/3) * modulus * sqrt(action.indenterRadiusM) * pow(zone.depthM, 1.5)
            #expect(abs(ref - zone.forceN) <= 1e-6 * ref)
            #expect(zone.strength >= previous[zone.id])
            previous[zone.id] = zone.strength
        }
    }
    var material = SurfacePreset.stock[0]
    material.modulusGPa = 0
    #expect(throws: StudioError.self) { try PressAction(material: material.id).compile([material]) }
}

@Test func pressMigrationAndExport() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Sample.hapticrules")
    let source = try Data(contentsOf: fixture)
    var p = try Project.read(source)
    #expect(try p.encoded() == source)
    let dial = try Engine.trigger(p)
    var press = PressAction(material: "steel")
    press.onYield = .hold
    press.yieldForceN = 750
    p.bench.press = press
    let loaded = try Project.read(p.encoded())
    #expect(loaded == p)
    #expect(loaded.version == 2)
    let strengths = try press.compile(p.bench.materials).map(\.strength)
    #expect(strengths.max() == 2)
    let obj = try JSONSerialization.jsonObject(with: Engine.trigger(loaded)) as? [String: Any]
    let effects = try #require(obj?["effects"] as? [[String: Any]])
    let effect = try #require(effects.first?["effect"] as? [String: Any])
    #expect(effect["strengths"] as? [Int] == strengths)
    p.bench.press = nil
    #expect(p.version == 1)
    #expect(try Engine.trigger(p) == dial)
    let report = try Engine.run(["press", fixture.path, "--material", "wood"])
    #expect(try JSONDecoder().decode([PressAction.Zone].self, from: Data(report.utf8)).count == 10)
}

@Test func pressReportsAreBoundedAndBreakIsLatched() {
    for breaks in [false, true] {
        var state = hc_press_state()
        var reports = [Int](), cracks = [Int](), clicks = [Int](), off = [Int]()
        for t in 0...1000 {
            let position = Double(t) / 1000
            let curve = Array(repeating: UInt8(1 + t % 8), count: 10)
            let flags = hc_press_update(&state, UInt64(t), position, curve, 100, 30, breaks ? 1 : 0, 50)
            #expect(flags >= 0)
            if flags & 3 != 0 { reports.append(t) }
            if flags & 4 != 0 { cracks.append(t) }
            if flags & 8 != 0 { clicks.append(t) }
            if flags & 2 != 0 { off.append(t) }
        }
        #expect(zip(reports, reports.dropFirst()).allSatisfy { $1 - $0 >= 50 })
        #expect(cracks.count == (breaks ? 1 : 0))
        #expect(clicks == cracks)
        #expect(off.count == cracks.count)
        if let first = cracks.first { #expect(off.first == max(first + 1, (reports.dropLast().last ?? 0) + 50)) }
        let curve = Array(repeating: UInt8(3), count: 10)
        #expect(hc_press_update(&state, 0, 0.5, curve, 100, 30, 1, 50) == -1)
        _ = hc_press_update(&state, 1100, 0, curve, 100, 30, 1, 50)
        #expect(hc_press_update(&state, 1200, 1, curve, 100, 30, 1, 50) == 12)
    }
}
