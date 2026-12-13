import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func stateDrive(_ block: Int, seed: UInt32, jitter: Float = 0.1, curve: ProximityCurve? = nil) -> [Int8] {
    var d = hc_director()
    hc_init(&d, seed)
    if let curve { #expect(curve.apply(&d)) }
    _ = hc_director_post_state(&d, 0, 115, 0.9, jitter, 0)
    _ = hc_director_post_state(&d, 1, 24, 0.6, 0, 0)
    _ = hc_director_post_state(&d, 2, 0.9, 1, 0, -0.7)
    for n in 0..<16 { _ = hc_fire(&d,0,Float(60+n),0.09,0.8,0,0.5,40) }
    var bytes = [Int8](repeating:0,count:24000)
    var scope = [Float](repeating:0,count:bytes.count)
    bytes.withUnsafeMutableBufferPointer { raw in
        scope.withUnsafeMutableBufferPointer { trace in
            for i in stride(from:0,to:12000,by:block) {
                hc_render_scope(&d,raw.baseAddress!+2*i,trace.baseAddress!+2*i,UInt32(min(block,12000-i)))
            }
        }
    }
    #expect(d.peakVoices == 16 && d.stolen == 0)
    #expect(scope.allSatisfy { $0.isFinite && abs($0) <= 1 })
    return bytes
}

@Test func statesAreIndependentOfBlockSizeAndSeeded() {
    let expected = stateDrive(32,seed: 789)
    for n in [64,256,480] { #expect(expected == stateDrive(n,seed:789)) }
    #expect(expected != stateDrive(32,seed:790))
}

@Test func boundedStateQueueDuckingAndRelease() {
    var d = hc_director()
    hc_init(&d,1)
    #expect(hc_director_post_state(&d,0,.infinity,1,0,0) == 0)
    #expect(hc_director_post_state(&d,1,12,2,0,0) == 0)
    #expect(hc_director_post_state(&d,2,.nan,1,0,0) == 0)
    for _ in 0..<32 { #expect(hc_director_post_state(&d,0,90,0.5,0,0) == 1) }
    #expect(hc_director_post_state(&d,0,90,0.5,0,0) == 0)
    #expect(d.stateDrops == 1)
    #expect(hc_fire(&d,0,100,0.02,0.6,0,0.05,40) == 1)
    var output = [Int8](repeating:0,count:900)
    hc_render(&d,&output,450)
    #expect(d.queued == 0 && d.duckLeft == 0)
    #expect(abs(d.stateGain - 0.5011872) < 0.00001)
    hc_render(&d,&output,1)
    #expect(d.stateGain == 1)
    #expect(hc_director_post_state(&d,0,90,0,0,0) == 1)
    hc_render(&d,&output,14)
    #expect(d.states.0.active == 1)
    hc_render(&d,&output,1)
    #expect(d.states.0.active == 0)
}

@Test func exactHeartbeatClockAndNextBeatRateChange() {
    var d = hc_director()
    hc_init(&d,456)
    var bytes = [Int8](repeating:0,count:2)
    _ = hc_director_post_state(&d,0,60,0.8,0,0)
    var times = [UInt64]()
    var last: Int8 = 0, maxDelta = 0
    for i in 0..<24000 {
        if i == 70 { _ = hc_director_post_state(&d,0,140,0.8,0,0) }
        hc_render(&d,&bytes,1)
        if d.heartbeatCount > times.count {
            times.append(d.heartbeatTick)
            #expect((0..<16).contains(i*16 - Int(d.heartbeatTick)))
        }
        maxDelta = max(maxDelta, abs(Int(last)-Int(bytes[0])))
        last = bytes[0]
    }
    #expect(times.count == 18)
    for (i,tick) in times.dropFirst().enumerated() {
        #expect(abs(Double(tick) - (48000 + Double(i)*2880000/140)) <= 1)
    }
    print("Heartbeat at 60 → 140 bpm, peak adjacent drive delta \(maxDelta) codes")
    #expect(maxDelta < 12)
}

@Test func proximityIncreasesWithCloseness() {
    var energy: Float = -1, period = Double.infinity
    for level: Float in [0,0.25,0.5,0.75,1] {
        var d = hc_director()
        hc_init(&d,1)
        _ = hc_director_post_state(&d,2,level,1,0,1)
        var samples = [Int8](repeating:0,count:6000)
        var trace = [Float](repeating:0,count:6000)
        hc_render_scope(&d,&samples,&trace,3000)
        let sum = trace.reduce(Float(0)) { $0 + $1*$1 }
        #expect(sum > energy && d.states.2.period < period)
        #expect(stride(from:0,to:6000,by:2).allSatisfy { trace[$0] == 0 })
        energy = sum
        period = d.states.2.period
    }
}

@Test func stateProjectAndLibraryRoundTrip() throws {
    var p = Project()
    let original = try Bake(p)
    p.bench.states = StateMix()
    let copy = try Project.read(p.encoded())
    #expect(copy.version == 2 && copy == p)
    let bake = try Bake(copy)
    #expect(bake.frames == 12000 && bake.samples.suffix(2).allSatisfy { $0 == 0 })
    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:out) }
    try FileManager.default.createDirectory(at:out,withIntermediateDirectories:false)
    #expect(throws: StudioError.self) { try Engine.export(copy,to:out.appendingPathComponent("lost.tactilepattern")) }
    for name in ["a","b"] {
        try Engine.library(current:copy,rules:nil,events:nil,output:out.appendingPathComponent(name))
    }
    let a = try Data(contentsOf: out.appendingPathComponent("a/contact-0001.wav"))
    let b = try Data(contentsOf: out.appendingPathComponent("b/contact-0001.wav"))
    #expect(a == b && a == Engine.actuatorClip(bake))
    p.bench.states = nil
    #expect(p.version == 1)
    #expect(try Bake(p).samples == original.samples)
    var invalid = StateMix()
    invalid.bpm = .infinity
    p.bench.states = invalid
    #expect(throws: StudioError.self) { try Bake(p) }
}

private func proximityRun(_ level: Float, _ curve: ProximityCurve?) -> (bytes: [Int8], energy: Float, period: Double) {
    var d = hc_director()
    hc_init(&d,1)
    if let curve { #expect(curve.apply(&d)) }
    _ = hc_director_post_state(&d,2,level,1,0,1)
    var samples = [Int8](repeating:0,count:6000)
    var trace = [Float](repeating:0,count:6000)
    hc_render_scope(&d,&samples,&trace,3000)
    return (samples, trace.reduce(Float(0)) { $0 + $1*$1 }, d.states.2.period)
}

@Test func defaultProximityTablesMatchTheFixedMappingAtEveryPoint() {
    for level: Float in [0,0.25,0.5,0.75,1] {
        let fixed = proximityRun(level,nil), table = proximityRun(level,ProximityCurve())
        #expect(fixed.period == table.period && fixed.bytes == table.bytes)
    }
}

@Test func editedProximityCurveStaysMonotoneAndChangesTheDrive() {
    var curve = ProximityCurve()
    curve.rateHz = [1,1.5,4,9,12]
    curve.strength = [0.1,0.2,0.3,0.8,1]
    var energy: Float = 0, period = Double.infinity
    for step in 0...20 {
        let level = Float(step)/20
        let run = proximityRun(level,curve)
        #expect(run.energy > energy && run.period < period)
        #expect(abs(48000/run.period - curve.rate(at:Double(level))) < 0.0001)
        energy = run.energy
        period = run.period
    }
    #expect(proximityRun(0.5,curve).bytes != proximityRun(0.5,nil).bytes)
    // A flat table holds the rate while closeness rises.
    curve.rateHz = [2,2,2,2,2]
    #expect(proximityRun(0.1,curve).period == 24000 && proximityRun(0.9,curve).period == 24000)
    let expected = stateDrive(32,seed:789,curve:curve)
    for n in [64,256,480] { #expect(expected == stateDrive(n,seed:789,curve:curve)) }
    #expect(expected != stateDrive(32,seed:789))
}

@Test func invalidProximityTablesLeaveTheDirectorUnchanged() {
    var d = hc_director()
    hc_init(&d,3)
    let rate: [Float] = [1,2,3,4,5], strength: [Float] = [0,0.2,0.4,0.6,1]
    #expect(hc_director_proximity_curve(&d,rate,strength) == 1 && d.proximityCurve == 1)
    let before = d
    let bad: [([Float],[Float])] = [
        ([1,2,1.5,4,5],strength), (rate,[0,0.5,0.4,0.6,1]), ([0.1,2,3,4,5],strength),
        ([1,2,3,4,12.5],strength), (rate,[0,0.2,0.4,0.6,1.01]), ([1,2,.nan,4,5],strength),
        (rate,[-0.1,0.2,0.4,0.6,1]), ([1,2,3,4,.infinity],strength)
    ]
    for (r,s) in bad { #expect(hc_director_proximity_curve(&d,r,s) == 0) }
    #expect(hc_director_proximity_curve(&d,rate,nil) == 0)
    #expect(hc_director_proximity_curve(&d,nil,strength) == 0)
    #expect(hc_director_proximity_curve(nil,rate,strength) == 0)
    #expect(withUnsafeBytes(of:before) { a in withUnsafeBytes(of:d) { b in a.elementsEqual(b) } })
    #expect(hc_director_proximity_curve(&d,nil,nil) == 1 && d.proximityCurve == 0)
}

@Test func proximityCurvePersistsClampsAndExports() throws {
    var p = Project()
    p.bench.states = StateMix()
    let plain = try p.encoded()
    #expect(!String(decoding:plain,as:UTF8.self).contains("proximityCurve"))
    let fixed = try Bake(p)
    var curve = ProximityCurve()
    #expect(curve.rate(at:0.35) == 0.5+5.5*0.35 && curve.strength(at:0.35) == 0.35)
    curve.setRate(20,at:2)
    #expect(curve.rateHz[2] == 4.625)
    curve.setRate(-1,at:0)
    #expect(curve.rateHz[0] == 0.25)
    curve.setStrength(0.9,at:1)
    #expect(curve.strength[1] == 0.5)
    curve.setStrength(.nan,at:4)
    curve.setRate(3,at:9)
    #expect(curve.strength[4] == 1 && curve.rateHz.count == 5)
    p.bench.states?.proximityCurve = curve
    let copy = try Project.read(p.encoded())
    #expect(copy.version == 2 && copy == p && copy.bench.states?.proximityCurve == curve)
    let edited = try Bake(copy)
    #expect(edited.frames == fixed.frames && edited.samples != fixed.samples)
    #expect(try Bake(copy).samples == edited.samples)
    for tables in [([1.0,2,1,4,5],[0.0,0.2,0.4,0.6,1]), ([1,2,3,4],[0,0.2,0.4,0.6,1]), ([1,2,3,4,5],[0,0.2,0.4,0.6,2])] {
        var invalid = p
        invalid.bench.states?.proximityCurve?.rateHz = tables.0
        invalid.bench.states?.proximityCurve?.strength = tables.1
        #expect(throws: StudioError.self) { try invalid.encoded() }
        #expect(throws: StudioError.self) { try Bake(invalid) }
    }
    let text = String(decoding:try p.encoded(),as:UTF8.self).replacingOccurrences(of:"4.625",with:"0.3")
    #expect(throws: StudioError.self) { try Project.read(Data(text.utf8)) }

    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:out) }
    try FileManager.default.createDirectory(at:out,withIntermediateDirectories:false)
    let first = out.appendingPathComponent("Curve.hapticrules").path
    #expect(try Engine.run(["states","--proximity-rates","1,2,4,8,12","--proximity-strengths","0.2,0.4,0.6,0.8,1","--out",first]) == first)
    let saved = try Project.read(Data(contentsOf:URL(fileURLWithPath:first)))
    #expect(saved.bench.states?.proximityCurve?.rateHz == [1,2,4,8,12])
    #expect(saved.bench.states?.proximityCurve?.strength == [0.2,0.4,0.6,0.8,1])
    let second = out.appendingPathComponent("Fixed.hapticrules").path
    _ = try Engine.run(["states",first,"--proximity-curve","fixed","--out",second])
    #expect(try Data(contentsOf:URL(fileURLWithPath:second)) == plain)
    let plainPath = out.appendingPathComponent("Plain.hapticrules").path
    _ = try Engine.run(["states","--out",plainPath])
    #expect(try Data(contentsOf:URL(fileURLWithPath:plainPath)) == plain)
    for bad in [["states","--proximity-rates","1,2,4,8","--out",out.appendingPathComponent("a.hapticrules").path],
                ["states","--proximity-rates","5,4,3,2,1","--out",out.appendingPathComponent("b.hapticrules").path],
                ["states","--proximity-rates","1,2,4,8,x","--out",out.appendingPathComponent("c.hapticrules").path],
                ["states",first,"--proximity-curve","fixed","--proximity-rates","1,2,4,8,12","--out",out.appendingPathComponent("d.hapticrules").path],
                ["states","--proximity-curve","linear","--out",out.appendingPathComponent("e.hapticrules").path],
                ["states","--out",first], ["states","--out",out.appendingPathComponent("f.json").path]] {
        #expect(throws: (any Error).self) { try Engine.run(bad) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:out.path).count == 3)

    var batch = ProfileBatch(saved)
    batch.materials = []; batch.heartbeatBPM = [60]; batch.breathsPerMinute = []; batch.proximityPercent = [50]
    var fixedProject = saved
    fixedProject.bench.states?.proximityCurve = nil
    for (name,project) in [("a",saved),("b",saved),("c",fixedProject)] {
        try Engine.bakeProfiles(batch,from:project,to:out.appendingPathComponent(name))
    }
    func file(_ folder: String, _ name: String) throws -> Data {
        try Data(contentsOf:out.appendingPathComponent(folder).appendingPathComponent(name))
    }
    for name in ["index.json","proximity-050.wav","proximity-050.tactilepattern","heartbeat-060.wav"] {
        #expect(try file("a",name) == file("b",name))
    }
    #expect(try file("a","proximity-050.wav") != file("c","proximity-050.wav"))
    #expect(try file("a","heartbeat-060.wav") == file("c","heartbeat-060.wav"))
    #expect(String(decoding:try file("a","index.json"),as:UTF8.self).contains("Custom proximity curve."))
    #expect(!String(decoding:try file("c","index.json"),as:UTF8.self).contains("Custom proximity curve."))
}

@Test func unifiedQueueMatchesImmediateFiresAndKeepsPostOrder() {
    func run(queued: Bool, block: Int) -> ([Int8], hc_director) {
        var d = hc_director()
        hc_init(&d,321)
        var bytes = [Int8](repeating:0,count:12000)
        func contact(_ kind: UInt32, _ hz: Float, _ level: Float, _ pan: Float) {
            if queued { #expect(hc_director_post_contact(&d,kind,hz,0.05,level,pan,0.3,80) == 1) }
            else { #expect(hc_fire(&d,kind,hz,0.05,level,pan,0.3,80) != 0) }
        }
        bytes.withUnsafeMutableBufferPointer { raw in
            var frame = 0
            func render(to end: Int) {
                while frame < end {
                    let n = min(block,end-frame)
                    hc_render(&d,raw.baseAddress!+2*frame,UInt32(n))
                    frame += n
                }
            }
            #expect(hc_director_post_state(&d,0,100,0.8,0.1,0) == 1)
            contact(0,90,0.7,-0.5)
            #expect(hc_director_post_state(&d,2,0.6,1,0,0.4) == 1)
            render(to:960)
            for n in 0..<20 { contact(UInt32(n % 5),Float(70+9*n),0.5,0) }
            #expect(hc_director_post_state(&d,1,20,0.5,0,0) == 1)
            render(to:2880)
            #expect(hc_director_post_state(&d,0,100,0,0,0) == 1)
            contact(3,140,0.9,0.2)
            render(to:6000)
        }
        return (bytes,d)
    }
    let direct = run(queued:false,block:32), unified = run(queued:true,block:32)
    #expect(direct.0 == unified.0 && direct.0.contains { $0 != 0 })
    #expect(unified.1.stolen == direct.1.stolen && unified.1.peakVoices == direct.1.peakVoices)
    #expect(unified.1.stolen == 4 && unified.1.queuePeak == 21 && direct.1.queuePeak == 2)
    #expect(unified.1.queued == 0 && unified.1.contactDrops == 0 && unified.1.stateDrops == 0)
    for n in [64,256,480] { #expect(run(queued:true,block:n).0 == unified.0) }
}

@Test func unifiedQueueBoundsOverflowAndRejectsInvalidContacts() {
    var d = hc_director()
    hc_init(&d,9)
    #expect(hc_director_post_contact(nil,0,100,0.02,0.5,0,0.05,40) == 0)
    for bad in [(UInt32(5),Float(100),Float(0.5)), (0,.nan,0.5), (0,10,0.5), (0,100,1.5), (9,100,0.5)] {
        #expect(hc_director_post_contact(&d,bad.0,bad.1,0.02,bad.2,0,0.05,40) == 0)
    }
    #expect(d.queued == 0 && d.contactDrops == 0)
    for i in 0..<32 {
        if i.isMultiple(of:2) { #expect(hc_director_post_contact(&d,0,100,0.02,0.5,0,0.05,40) == 1) }
        else { #expect(hc_director_post_state(&d,1,12,0.5,0,0) == 1) }
    }
    #expect(hc_director_post_contact(&d,0,100,0.02,0.5,0,0.05,40) == 0)
    #expect(hc_director_post_contact(&d,0,100,0.02,0.5,0,0.05,40) == 0)
    #expect(hc_director_post_state(&d,0,90,0.5,0,0) == 0)
    #expect(hc_director_post_contact(&d,0,.infinity,0.02,0.5,0,0.05,40) == 0)
    #expect(d.contactDrops == 2 && d.stateDrops == 1 && d.queued == 32 && d.queuePeak == 32)
    // Nothing is admitted before the owner renders. A direct fire still is.
    #expect(d.peakVoices == 0 && d.duckLeft == 0 && d.states.1.active == 0)
    var output = [Int8](repeating:0,count:2)
    hc_render(&d,&output,0)
    #expect(d.queued == 0 && d.peakVoices == 16 && d.stolen == 0 && d.states.1.active == 1)
    #expect(d.duckLeft == d.duckFrames && d.duckFrames == 450)
    // The ring wraps after a partial drain and keeps accepting 32 entries.
    for _ in 0..<3 {
        for _ in 0..<32 { #expect(hc_director_post_contact(&d,4,120,0.01,0.3,0,0.01,1) == 1) }
        #expect(hc_director_post_contact(&d,4,120,0.01,0.3,0,0.01,1) == 0)
        hc_render(&d,&output,1)
        #expect(d.queued == 0)
    }
    #expect(d.contactDrops == 5 && d.stolen == 3*32)
}
