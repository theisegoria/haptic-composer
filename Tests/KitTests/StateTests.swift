import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func stateDrive(_ block: Int, seed: UInt32, jitter: Float = 0.1) -> [Int8] {
    var d = hc_director()
    hc_init(&d, seed)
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
