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

private let pressTravel = [0.0,2,7,16,29,49,75,106,141,180].map { $0/1e6 }

@Test func pressTravelValidatesTablesAndMatchesIndependentForces() throws {
    var press = PressAction(material:"wood")
    let material = try #require(SurfacePreset.stock.first { $0.id=="wood" })
    let linear = try press.compile([material])
    press.depthTableM = press.depthsM
    let identical = try press.compile([material])
    #expect(identical.map(\.forceN) == linear.map(\.forceN))
    press.depthTableM = pressTravel
    let zones = try press.compile([material])
    #expect(zones.map(\.depthM)==pressTravel)
    let coefficient = 4.0/3*material.modulusGPa*1e9*sqrt(press.indenterRadiusM)/(1-pow(material.poisson,2))
    var peak = 0.0
    for tick in 1...1000 {
        let t = Double(tick)/1000, q = 9*t
        let i = min(8,Int(q))
        let h = (1-(q-Double(i)))*pressTravel[i]+(q-Double(i))*pressTravel[i+1]
        let force = zones[9].forceN*press.forceFraction(at:t)
        let independent = coefficient*pow(h,1.5)
        peak = max(peak,abs(force-independent)/independent)
    }
    #expect(peak<1e-6)
    #expect(press.forceFraction(at:0)==0 && press.forceFraction(at:1)==1)
    #expect(press.forceFraction(at:.nan) == -1 && press.forceFraction(at:1.1) == -1)
    var p = Project()
    p.bench.press = press
    let data = try p.encoded()
    #expect(try Project.read(data)==p)
    let plan = try CalibrationPlan(project:p,seed:73)
    #expect(plan.schemaVersion==2 && plan.depthTableM==pressTravel)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    _ = try CalibrationSession.create(plan,at:folder)
    #expect(try CalibrationSession(opening:folder).plan == plan)
    #expect(try plan.stimulus(.materialForce,high:true) != plan.stimulus(.materialForce,high:false))
    for bad in [[],[0,1],Array(repeating:0,count:10),Array(repeating:1,count:10),
                [0,2e-6,0,0,0,0,0,0,0,1e-4],[0,0,0,0,0,0,0,0,0,.infinity],
                [0,0,0,0,0,0,0,0,0,1]] as [[Double]] {
        press.depthTableM = bad
        #expect(throws:StudioError.self) { try press.compile([material]) }
    }
    print("Ten-zone interpolation · 1000 loads · peak relative error \(peak)")
}

@Test func pressHostConfirmsOnlyAcceptedReportsAndRetriesOff() throws {
    var host = hc_press_host(), d = hc_director()
    hc_init(&d,42)
    var strengths = [UInt8](repeating:4,count:10)
    func update(_ time: UInt64, _ travel: Double) -> Int32 {
        hc_press_dispatch(&host,&d,time,travel,pressTravel,strengths,100,30,1,60,{ _,tick,curve in
            if tick==0 || tick==120 { return 0 }
            return (tick==60 && curve?[9]==4) || (tick==180 && curve==nil) ? 1:0
        },nil)
    }
    #expect(update(0,0.1)==HC_PRESS_BUSY)
    #expect(update(59,0.1)==0 && host.state.active==0)
    #expect(update(60,0.1)==HC_PRESS_CURVE)
    #expect(update(65,1)==(HC_PRESS_CLICK|HC_PRESS_CRACK))
    #expect(update(119,1)==0 && host.state.active==1)
    #expect(update(120,0)==HC_PRESS_BUSY)
    #expect(host.state.pending_off==1 && host.state.active==1)
    #expect(update(130,1)==0)
    #expect(update(180,0)==HC_PRESS_OFF)
    #expect(update(240,0)==0 && host.state.active==0 && host.state.pending_off==0)
    #expect(host.attempts==4 && host.accepted==2 && host.rejected==2)
    #expect(host.fractures==1 && host.clicks==1 && d.peakVoices==2)
    strengths[0]=0
    #expect(update(241,1) == -1 && host.state.last_update_ms==240)
    strengths[0]=1
    #expect(update(239,1) == -1 && host.state.last_update_ms==240)
    #expect(hc_press_dispatch(&host,&d,242,0.5,pressTravel,strengths,100,30,1,50,nil,nil) == -1)
}

@Test func shortReleaseSurvivesThrottleRepressAndBusyTransport() {
    for rejectFirstOff in [false,true] {
        var host = hc_press_host(), d = hc_director()
        hc_init(&d,95)
        let strengths = Array(repeating:UInt8(2),count:10)
        func update(_ t: UInt64,_ travel: Double) -> Int32 {
            let accept: hc_press_submit = { _,_,_ in 1 }
            let busy: hc_press_submit = { _,now,curve in now == 51 && curve==nil ? 0:1 }
            return hc_press_dispatch(&host,&d,t,travel,nil,strengths,100,0,0,50,
                                     rejectFirstOff ? busy:accept,nil)
        }
        #expect(update(1,0.5)==HC_PRESS_CURVE)
        #expect(update(10,0)==0 && host.state.pending_off==1)
        #expect(update(20,0.5)==0)
        #expect(update(50,0.5)==0)
        if rejectFirstOff {
            #expect(update(51,0.5)==HC_PRESS_BUSY)
            #expect(update(100,0.5)==0 && host.state.pending_off==1)
        }
        let t: UInt64 = rejectFirstOff ? 101:51
        #expect(update(t,0.5)==HC_PRESS_OFF && host.state.active==0)
        #expect(update(t+49,0.5)==0)
        #expect(update(t+50,0.5)==HC_PRESS_CURVE)
        #expect(update(t+100,0)==HC_PRESS_OFF)
        #expect(host.accepted==4 && host.state.pending_off==0)
        #expect(host.rejected == (rejectFirstOff ? 1:0))
    }
}

@Test func pressSweepRoundTripsProfilesAndRejectsAmbiguity() throws {
    let file = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Press.hapticrules")
    let p = try Project.read(Data(contentsOf:file))
    #expect(try p.encoded()==Data(contentsOf:file))
    let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".hapticrules")
    defer { try? FileManager.default.removeItem(at:out) }
    let args = ["press",file.path,"--material","wood","--depths-um","0,2,7,16,29,49,75,106,141,180",
                "--yield-n","450","--on-yield","break"]
    _ = try Engine.run(args+["--out",out.path])
    let saved = try Project.read(Data(contentsOf:out))
    #expect(saved.bench.press?.depthTableM==pressTravel)
    let sweep = try Engine.run(["press-sweep",out.path])
    let run = try JSONDecoder().decode(PressSweep.self,from:Data(sweep.utf8))
    #expect(run.transport=="offline" && run.finalOff)
    #expect(run.events.map(\.action)==["curve","fracture","detent","off"])
    #expect(run.events.map(\.milliseconds)==[1,558,558,559])
    #expect(run.clicks==1 && run.fractures==1 && run.reports==2 && run.rejections==0)
    var hold = try #require(saved.bench.press)
    hold.onYield = .hold
    let steady = try hold.sweep(saved.bench.materials)
    #expect(steady.events.map(\.milliseconds)==[1,2100])
    #expect(steady.finalOff && steady.fractures==0 && steady.clicks==0)
    #expect(throws:StudioError.self) { try Engine.run(args+["--step-um","15"]) }
    #expect(throws:StudioError.self) { try Engine.run(["press",file.path,"--depths-um","0,1,bad"]) }
    #expect(throws:(any Error).self) { try Engine.run(args+["--out",out.path]) }
}

@Test func missingPressMaterialFieldsAreNamed() throws {
    let encoded = try JSONEncoder().encode(SurfacePreset.stock)
    let all = try #require(JSONSerialization.jsonObject(with:encoded) as? [[String:Any]])
    for key in ["modulusGPa","poisson"] {
        var missing = all
        missing[1].removeValue(forKey:key)
        let data = try JSONSerialization.data(withJSONObject:missing)
        do {
            _ = try Workbench.presets(from:data)
            Issue.record("Accepted an incomplete material.")
        } catch let problem as StudioError {
            #expect(problem.message.contains(key) && problem.message.contains("2"))
        }
    }
}
