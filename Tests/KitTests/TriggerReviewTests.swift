import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
private let source = examples.appendingPathComponent("Right-trigger.json")
private typealias Object = [String:Any]

private func changed(_ body: (inout Object) throws -> Void) throws -> Data {
    var json = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:source)) as? Object)
    try body(&json)
    return try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys])
}

@Test func triggerReviewComparesProjectAndSavedSettingsWithoutMetadataOrWrites() throws {
    let projectURL = examples.appendingPathComponent("Press.hapticrules")
    let project = try Project.read(Data(contentsOf:projectURL))
    let original = try Data(contentsOf:source)
    let review = try TriggerReview.read(source,project:project)
    let timing = try #require(review.recorded.timing)
    #expect(timing.changes == 5 && timing.queueHighWater == 2 && timing.maximumReportedInputAgeMS == 8)
    #expect(timing.pressed == 2 && timing.released == 2 && timing.maxServiceGapMS == 45)
    #expect(timing.medianReadbackMS == 21 && timing.maximumReadbackMS == 24)
    #expect(timing.observed == 3 && timing.superseded == 1 && timing.unobserved == 0)
    #expect(review.recorded.events.compactMap(\.observedAfterMS) == [11,24,21])
    #expect(review.modeledOriginal?.events.map(\.ms) == [8,28,58,108,158])
    #expect(review.modeledProject?.events.map(\.ms) == [8,105])
    #expect(review.modeledProject?.yields == 0 && review.modeledOriginal?.yields == 1)
    #expect(review.modeledProject?.strengths == review.modeledOriginal?.strengths)
    let args = [source.path,"--rules",projectURL.path,"--require-replay"]
    let output = try TriggerReview.command(args+["--json"])
    #expect(try output == review.json())
    #expect(!output.contains("Simulated trigger") && !output.contains("started") && !output.contains(source.path))
    #expect(try TriggerReview.command(args).contains("simulated at 1 kHz"))
    #expect(try Data(contentsOf:source) == original)
    for invalid in [["--rules"],["--out","a"],["--json","--json"],["--require-replay","--require-replay"],
                    ["--rules","--json"],["--rules",examples.appendingPathComponent("Sample.hapticrules").path]] {
        #expect(throws:StudioError.self) { try TriggerReview.command([source.path]+invalid) }
    }
}

@Test func triggerReviewProtectsAgainstInvalidInputsTimingAndReadbackAttribution() throws {
    for (key,value) in [("channel","left" as Any),("calibratedForce",true),("format","haptic.trigger-trial.v2"),
                        ("gain",1.5),("modulusGPa",-5),("fractures",2),("offRequests",7),("samples",1),
                        ("pressedEdges",1),("releasedEdges",3),("peakTravel",0.2),("queueHighWater",65),
                        ("resetCheck","notNeeded"),("normalizedStrengths",Array(repeating:1,count:10))] {
        let data = try changed { $0[key] = value }
        #expect(throws:StudioError.self) { try TriggerReview.inspect(data) }
    }
    let corrupt: [(String,Int,String,Any)] = [
        ("inputs",1,"ms",7),("inputs",0,"travel",1.2),("inputs",2,"travel",0.01),
        ("inputs",4,"inputElapsedMS",1),("inputs",4,"reportedAgeMS",251),
        ("requests",0,"observedAfterMS",99),("requests",2,"observedAfterMS",71),
        ("requests",0,"ms",7),("requests",1,"mode","feedback"),
        ("events",2,"kind","badEvent"),("events",2,"ms",17),
        ("modeChanges",0,"mode","other"),("modeChanges",1,"ms",20),("modeChanges",2,"mode","feedback")
    ]
    for (name,index,field,value) in corrupt {
        let data = try changed { object in
            var rows = try #require(object[name] as? [Object])
            rows[index][field] = value
            object[name] = rows
        }
        #expect(throws:StudioError.self) { try TriggerReview.inspect(data) }
    }
    let partial = try changed { $0["requests"] = nil }
    #expect(throws:StudioError.self) { try TriggerReview.inspect(partial) }
    #expect(throws:StudioError.self) { try TriggerReview.inspect(Data("{".utf8)) }
}

@Test func triggerReviewRefusesIncompleteReplayAndPreservesOlderSummaries() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    let report = root.appendingPathComponent("test.json")
    let blocks: [(TriggerReview.Block,(inout Object) -> Void)] = [
        (.legacy,{ object in
            for key in ["inputs","inputSource","pressedEdges","releasedEdges","omittedInputs","queueHighWater",
                        "maxServiceGapMS","lastReadbackMS","requests","modeChanges","resetCheck"] { object[key] = nil }
        }),
        (.omittedChanges,{ $0["omittedInputs"] = 1 }),
        (.serviceGap,{ $0["maxServiceGapMS"] = 251; $0["elapsedMS"] = 300 }),
        (.serviceGap,{ $0["elapsedMS"] = 5000 }),
        (.queueFull,{ $0["queueHighWater"] = 64 }),
        (.interrupted,{ $0["ended"] = "ownershipLost" }),
        (.resetPending,{ $0["resetCheck"] = "waiting" }),
        (.timeLimit,{ $0["elapsedMS"] = UInt64.max })
    ]
    for (expected,modify) in blocks {
        let recorded = try changed(modify)
        try recorded.write(to:report)
        let result = try TriggerReview.read(report)
        #expect(result.replayBlocked == expected && result.modeledOriginal == nil)
        #expect(result.recorded.events.count == 6 && result.recorded.fractures == 1)
        #expect((result.recorded.timing == nil) == (expected == .legacy))
        #expect(try TriggerReview.command([report.path]).contains(expected.label))
        #expect(throws:StudioError.self) { try TriggerReview.command([report.path,"--require-replay"]) }
        #expect(try Data(contentsOf:report) == recorded)
    }
    let bounded = try changed {
        $0["ended"] = "timeout"
        $0["elapsedMS"] = 12004
        $0["samples"] = 301
        $0["lastReadbackMS"] = 12004
    }
    #expect(try TriggerReview.inspect(bounded).modeledOriginal?.durationMS == 12000)
    let huge = root.appendingPathComponent("oversize.json")
    _ = FileManager.default.createFile(atPath:huge.path,contents:nil)
    let file = try FileHandle(forWritingTo:huge)
    try file.truncate(atOffset:(8 << 20)+1)
    try file.close()
    #expect(throws:StudioError.self) { try TriggerReview.read(huge) }
    let link = root.appendingPathComponent("alias.json")
    try FileManager.default.createSymbolicLink(at:link,withDestinationURL:source)
    #expect(throws:StudioError.self) { try TriggerReview.read(link) }
}

@Test func triggerReviewPredictionMatchesTheHostWithoutOutput() throws {
    for nonlinear in [false,true] {
        for breaks: Int32 in [0,1] {
            var state = hc_press_state(), host = hc_press_host(), director = hc_director()
            hc_init(&director,789)
            let levels: [UInt8] = [1,1,1,2,2,3,5,6,7,8]
            let depths = nonlinear ? (0...9).map { Double($0*$0)*1e-6 } : []
            var mismatch = 0, cracks = [Int]()
            for ms in 0...12000 {
                let t = ms%2000
                let value = Double(min(t,2000-t))/1000
                let (predicted,actual) = depths.withUnsafeBufferPointer { buffer in
                    let table = nonlinear ? buffer.baseAddress : nil
                    return (
                        hc_press_predict(&state,UInt64(ms),value,table,levels,2800,1400,breaks,50),
                        hc_press_dispatch_tuned(&host,&director,UInt64(ms),value,table,levels,2800,1400,breaks,
                                                50,0.45,{ _,_,_ in 1 },nil)
                    )
                }
                if predicted != actual || predicted < 0 { mismatch += 1 }
                if predicted & Int32(HC_PRESS_CRACK) != 0 { cracks.append(ms) }
            }
            // At half the zone-nine force, (depth / end)^1.5 must cross 0.5.
            // The quadratic table is interpolated linearly between adjacent knots.
            let expected = (0..<6).map { cycle in cycle*2000 + (nonlinear ? 793 : 630) }
            #expect(mismatch == 0 && cracks == (breaks == 1 ? expected : []))
            #expect(state.active == 0 && state.pending_off == 0)
            print("12,001 host decisions · table \(nonlinear) · break \(breaks) · mismatches \(mismatch) · yields \(cracks)")
        }
    }
}
