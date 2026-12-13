import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func calibrationDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("practice-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

@Test func calibrationOrderBalancesAllAxesAndReplaysTheSeed() throws {
    for n in [2,4,6,8] {
        let plan = try CalibrationPlan(project:Project(),seed:73,repetitions:n)
        let again = try CalibrationPlan(project:Project(),seed:73,repetitions:n)
        let changed = try CalibrationPlan(project:Project(),seed:174,repetitions:n)
        let pairs = plan.schedule
        #expect(pairs.count == 4*n)
        #expect(pairs == again.schedule && pairs != changed.schedule)
        for axis in CalibrationPlan.Axis.allCases {
            let axisPairs = pairs.filter { $0.axis == axis }
            #expect(axisPairs.count == n && axisPairs.filter(\.highFirst).count == n/2)
        }
        for i in stride(from:0,to:pairs.count,by:4) {
            #expect(Set(pairs[i..<(i+4)].map(\.axis)).count == 4)
        }
    }
    #expect(throws:StudioError.self) { try CalibrationPlan(project:Project(),seed:0,repetitions:3) }
}

@Test func calibrationAlternativesAlterControllerBytesOnOnlyTheRequestedAxis() throws {
    let plan = try CalibrationPlan(project:Project(),seed:73)
    for surface in SurfacePreset.stock {
        let p = try CalibrationPlan(project:Project(),material:surface.id,seed:0)
        func strengths(_ high: Bool) throws -> [Int] {
            let data = try p.stimulus(.materialForce,high:high)
            let item = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
            let effects = try #require(item["effects"] as? [[String:Any]])
            let effect = try #require(effects.first?["effect"] as? [String:Any])
            return try #require(effect["strengths"] as? [Int])
        }
        let firm = try strengths(false), soft = try strengths(true)
        #expect(firm.count == 10 && soft.count == 10 && firm != soft)
        #expect(zip(firm,soft).allSatisfy { $0 >= $1 })
    }
    func drive(_ axis: CalibrationPlan.Axis, _ high: Bool) throws -> [Int] {
        let bytes = try plan.stimulus(axis,high:high)
        #expect(try bytes == plan.stimulus(axis,high:high))
        return bytes.map { Int(Int8(bitPattern:$0)) }
    }
    let faint = try drive(.yieldClick,false), strong = try drive(.yieldClick,true)
    #expect(faint.count == 1800 && strong.count == 1800)
    #expect(faint.prefix(600).allSatisfy { $0 == 0 } && strong.dropFirst(780).allSatisfy { $0 == 0 })
    #expect(strong.map(abs).max()! > 2*faint.map(abs).max()!)
    let c1 = try drive(.heartbeatCarrier,false), c2 = try drive(.heartbeatCarrier,true)
    #expect(c1.count == 24000 && c2.count == 24000)
    #expect(c1.prefix(300) != c2.prefix(300))
    // A 42 Hz primary stays positive longer than a 58 Hz primary.
    #expect(c1[60] > 0 && c2[60] < 0)
    let g1 = try drive(.pulseGap,false), g2 = try drive(.pulseGap,true)
    #expect(g1.prefix(600) == g2.prefix(600))
    // At 90 bpm the secondary onsets are 320 and 560 drive frames.
    #expect(g1[644..<768].contains { abs($0) > 5 } && g2[644..<768].allSatisfy { $0 == 0 })
    #expect(g2[1124..<1248].contains { abs($0) > 5 } && g1[1124..<1248].allSatisfy { $0 == 0 })
}

@Test func calibrationCOptionsLeaveLegacyOutputAndABIFunctionsAvailable() {
    var a = hc_director(), b = hc_director()
    hc_init(&a,789)
    hc_init(&b,789)
    _ = hc_director_post_state(&a,0,90,0.6,0,0)
    _ = hc_director_post_state(&b,0,90,0.6,0,0)
    var raw = [Int8](repeating:0,count:12000), alt = raw
    #expect(hc_render_pulses(&b,&alt,nil,6000,39,0.21) == 0)
    #expect(hc_render_pulses(&b,&alt,nil,6000,48,.nan) == 0)
    #expect(hc_fire_yield_click(&b,.infinity) == 0)
    #expect(b.clockTicks == 0 && b.queued == 1 && alt == raw)
    hc_render(&a,&raw,6000)
    #expect(hc_render_pulses(&b,&alt,nil,6000,48,0.21) == 1)
    #expect(raw == alt)
}

@Test func calibrationRehearsalResumesAndNeverPromotesPracticeChoices() throws {
    let root = try calibrationDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let rules = root.appendingPathComponent("Input.hapticrules")
    let original = try Project().encoded()
    try original.write(to:rules)
    let session = root.appendingPathComponent("Practice")
    let report = root.appendingPathComponent("Report")
    let start = ["calibrate","start",rules.path,"--repetitions","2","--seed","73","--out",session.path]
    _ = try Engine.run(start)
    #expect(throws:StudioError.self) { try Engine.run(start) }
    #expect(throws:StudioError.self) { try Engine.run(["calibrate","finish",session.path,"--out",report.path]) }
    for n in 1...8 {
        _ = try Engine.run(["calibrate","pair",session.path])
        let loaded = try CalibrationSession(opening:session)
        #expect(loaded.prepared && loaded.completed == n-1 && loaded.plan.mode == .rehearsal)
        #expect(loaded.plan.controllerModel == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath:loaded.pairFolder.path).sorted()
        #expect(names == ["A.s8","B.s8"] || names == ["A.tactiletrigger","B.tactiletrigger"])
        let answer = ["calibrate","answer",session.path,"--trial",String(n),"--choice","A"]
        #expect(throws:StudioError.self) { try Engine.run(answer+["--felt-both"]) }
        _ = try Engine.run(answer)
        #expect(throws:StudioError.self) { try Engine.run(answer) }
        #expect(throws:StudioError.self) { try loaded.record(trial:n,choice:.b,feltBoth:false) }
    }
    let final = try CalibrationSession(opening:session)
    #expect(final.isComplete)
    #expect(try final.results().allSatisfy { $0.lowVotes == 1 && $0.highVotes == 1 && $0.chosen == nil })
    _ = try Engine.run(["calibrate","finish",session.path,"--out",report.path])
    #expect(try FileManager.default.contentsOfDirectory(atPath:report.path) == ["results.json"])
    let json = try String(contentsOf:report.appendingPathComponent("results.json"),encoding:.utf8)
    #expect(json.contains("rehearsal") && !json.contains("chosen") && !json.contains(root.path))
    #expect(try Data(contentsOf:rules) == original)
}

@Test func calibrationRefusesUnconfirmedReportsOrChangedPairs() throws {
    let root = try calibrationDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    #expect(throws:StudioError.self) { try CalibrationPlan(project:Project(),mode:.operatorReported,seed:1) }
    #expect(throws:StudioError.self) { try CalibrationPlan(project:Project(),mode:.operatorReported,model:"  ",seed:1) }
    #expect(throws:StudioError.self) { try CalibrationPlan(project:Project(),model:"not allowed",seed:1) }
    // Validation only. No simulated or real operator answers are persisted.
    let pending = try CalibrationPlan(project:Project(),mode:.operatorReported,model:"Validation fixture",seed:1)
    let folder = root.appendingPathComponent("Pending")
    let session = try CalibrationSession.create(pending,at:folder).preparePair()
    #expect(throws:StudioError.self) { try session.record(trial:1,choice:.a,feltBoth:false) }
    #expect(throws:StudioError.self) { try session.record(trial:1,choice:.tie,feltBoth:false) }
    #expect(!FileManager.default.fileExists(atPath:folder.appendingPathComponent("answer-01.json").path))
    let files = try FileManager.default.contentsOfDirectory(at:session.pairFolder,includingPropertiesForKeys:nil)
    let first = try #require(files.first)
    try Data("altered".utf8).write(to:first)
    #expect(throws:StudioError.self) { try CalibrationSession(opening:folder) }
    let plan = folder.appendingPathComponent("plan.json")
    try Data("{}".utf8).write(to:plan)
    #expect(throws:StudioError.self) { try CalibrationSession(opening:folder) }
}
