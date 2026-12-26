import CryptoKit
import Foundation
import Testing
@testable import StudioKit

// Haptic Preview (the iPhone host) writes answer files and `.hapticreview`
// bundles. These tests build answer files in the shape its code encodes and
// read a copy of its replay fixture. No controller or phone is involved.

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("host-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

private func hex(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }

/// The pair digest as the phone computes it: each file name in sorted order
/// followed by the file's SHA-256, concatenated and hashed again.
private func phonePairHash(_ folder: URL) throws -> String {
    var joined = ""
    for name in try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted() {
        joined += name + hex(try Data(contentsOf:folder.appendingPathComponent(name)))
    }
    return hex(Data(joined.utf8))
}

/// An answer file with the phone's keys, sorted and pretty printed, with an RFC 3339 date.
private func phoneAnswer(_ session: CalibrationSession, choice: String, feltBoth: Bool, at folder: URL,
                         change: (inout [String:Any]) -> Void = { _ in }) throws -> URL {
    let trigger = session.nextAxis == .materialForce
    var fields: [String:Any] = [
        "session":session.folder.lastPathComponent,"trial":session.completed+1,"choice":choice,"feltBoth":feltBoth,
        "host":["app":"haptic-preview","mode":trigger ? "trigger" : "rendered"],
        "pairSHA256":try phonePairHash(session.pairFolder),"fidelity":trigger ? "faithful" : "approximate",
        "gain":0.25,"controllerModel":"Synthetic","answeredAt":ISO8601DateFormatter().string(from:Date())]
    change(&fields)
    let url = folder.appendingPathComponent("phone-\(UUID().uuidString).json")
    try JSONSerialization.data(withJSONObject:fields,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:url)
    return url
}

@Test func calibrationRecordsHostAnswerFilesAndKeepsApproximateOnesApart() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let rules = root.appendingPathComponent("Rules.hapticrules")
    try Project().encoded().write(to:rules)
    let folder = root.appendingPathComponent("Practice"), report = root.appendingPathComponent("Report")
    _ = try Engine.run(["calibrate","start",rules.path,"--repetitions","2","--seed","73","--out",folder.path])
    var faithful = 0, approximate = 0, skipped = 0
    for n in 1...8 {
        _ = try Engine.run(["calibrate","pair",folder.path])
        let session = try CalibrationSession(opening:folder)
        let names = try FileManager.default.contentsOfDirectory(atPath:session.pairFolder.path).sorted()
        let file: URL
        if session.nextAxis == .materialForce {
            #expect(names == ["A.tactiletrigger","B.tactiletrigger"])
            file = try phoneAnswer(session,choice:"A",feltBoth:true,at:root)
            faithful += 1
        } else if skipped == 0 {
            // The phone's default: a sampled pair is skipped without being tried.
            file = try phoneAnswer(session,choice:"skip",feltBoth:false,at:root) {
                $0["skipReason"] = "The phone can only approximate sampled actuator clips."
            }
            skipped += 1
        } else {
            #expect(names == ["A.s8","B.s8"])
            file = try phoneAnswer(session,choice:"B",feltBoth:true,at:root)
            approximate += 1
        }
        let output = try Engine.run(["calibrate","answer",folder.path,"--from-file",file.path])
        #expect(output.hasPrefix("Recorded trial \(n) from haptic-preview: "))
        #expect(output.contains(session.nextAxis == .materialForce ? "faithful, gain 25%" : "approximate, gain 25%"))
        // An answered trial cannot be answered again, from a file or by hand.
        #expect(throws:StudioError.self) { try Engine.run(["calibrate","answer",folder.path,"--from-file",file.path]) }
        let saved = try String(contentsOf:folder.appendingPathComponent(String(format:"answer-%02d.json",n)),encoding:.utf8)
        #expect(saved.contains("\"host\"") && saved.contains("\"controllerModel\" : \"Synthetic\""))
        // Rehearsal stores the choice as practice, without a confirmation of its own.
        #expect(saved.contains("\"feltBoth\" : false,\n  \"host\""))
    }
    #expect(faithful == 2 && skipped == 1 && approximate == 5)
    let final = try CalibrationSession(opening:folder)
    #expect(final.isComplete && final.approximateAnswers == 5)
    let rows = try final.results()
    for row in rows {
        if row.axis == .materialForce {
            #expect(row.lowVotes+row.highVotes == 2 && row.approximate == nil && row.skipped == 0)
        } else {
            #expect(row.lowVotes == 0 && row.highVotes == 0 && row.tied == 0)
            #expect((row.approximate ?? 0)+row.skipped == 2)
        }
        #expect(row.chosen == nil)
    }
    #expect(rows.compactMap(\.approximate).reduce(0,+) == 5 && rows.map(\.skipped).reduce(0,+) == 1)
    let message = try Engine.run(["calibrate","finish",folder.path,"--out",report.path])
    #expect(message.contains("5 approximate host answers are reported apart"))
    let json = try String(contentsOf:report.appendingPathComponent("results.json"),encoding:.utf8)
    #expect(json.contains("\"hosted\"") && json.contains("\"approximate\" : ") && json.contains("\"gain\" : 0.25"))
    #expect(!json.contains("chosen") && !json.contains(root.path))
}

@Test func calibrationTypedAnswersStayFreeOfHostFields() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let folder = root.appendingPathComponent("Practice")
    let plan = try CalibrationPlan(project:Project(),seed:73,repetitions:2)
    var session = try CalibrationSession.create(plan,at:folder)
    for n in 1...8 { session = try session.preparePair().record(trial:n,choice:n % 2 == 0 ? .a : .skip,feltBoth:false) }
    let answer = try String(contentsOf:folder.appendingPathComponent("answer-02.json"),encoding:.utf8)
    #expect(!answer.contains("host") && session.lastHostedAnswer == nil && session.approximateAnswers == 0)
    try session.exportResults(to:root.appendingPathComponent("Report"))
    let json = try String(contentsOf:root.appendingPathComponent("Report/results.json"),encoding:.utf8)
    #expect(!json.contains("hosted") && !json.contains("approximate"))
}

@Test func calibrationOversizedHostedRecordLeavesTrialReadyToRetry() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let folder = root.appendingPathComponent("Practice")
    let plan = try CalibrationPlan(project:Project(),seed:73,repetitions:2)
    let session = try CalibrationSession.create(plan,at:folder).preparePair()
        .record(trial:1,choice:.a,feltBoth:false).preparePair()
    let first = folder.appendingPathComponent("answer-01.json")
    let saved = try Data(contentsOf:first)
    let small = try phoneAnswer(session,choice:"skip",feltBoth:false,at:root) { $0["skipReason"] = "" }
    // The phone file fits exactly. Adding the session's own fields takes it over the limit.
    let padding = 128 * 1024 - (try Data(contentsOf:small)).count
    let large = try phoneAnswer(session,choice:"skip",feltBoth:false,at:root) {
        $0["skipReason"] = String(repeating:"x",count:padding)
    }
    try #require(try Data(contentsOf:large).count == 128 * 1024)
    #expect(throws:StudioError.self) { try session.record(answerFile:large) }
    #expect(throws:StudioError.self) { try Engine.run(["calibrate","answer",folder.path,"--from-file",large.path]) }
    #expect(!FileManager.default.fileExists(atPath:folder.appendingPathComponent("answer-02.json").path))
    #expect(try Data(contentsOf:first) == saved)
    let resumed = try CalibrationSession(opening:folder)
    #expect(resumed.completed == 1 && resumed.prepared)
    #expect(try resumed.record(answerFile:small).completed == 2)
}

@Test func calibrationRejectsHostAnswersThatDoNotMatchTheSession() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let folder = root.appendingPathComponent("Practice")
    let plan = try CalibrationPlan(project:Project(),seed:73,repetitions:2)
    let unprepared = try CalibrationSession.create(plan,at:folder)
    let session = try unprepared.preparePair()
    let trigger = session.nextAxis == .materialForce
    let decisive = (choice:"A",feltBoth:true)
    func rejected(_ change: @escaping (inout [String:Any]) -> Void) throws {
        let file = try phoneAnswer(session,choice:decisive.choice,feltBoth:decisive.feltBoth,at:root,change:change)
        #expect(throws:StudioError.self) { try session.record(answerFile:file) }
        #expect(throws:StudioError.self) { try Engine.run(["calibrate","answer",folder.path,"--from-file",file.path]) }
    }
    // A pair hash that is not this session's digest of the current pair.
    try rejected { $0["pairSHA256"] = String(repeating:"0",count:64) }
    try rejected { $0["pairSHA256"] = hex(Data("another pair".utf8)) }
    try rejected { $0["trial"] = 2 }
    try rejected { $0["trial"] = 0 }
    try rejected { $0["host"] = ["app":"another-host","mode":trigger ? "trigger" : "rendered"] }
    try rejected { $0["host"] = ["app":"haptic-preview","mode":trigger ? "rendered" : "trigger"] }
    try rejected { $0["fidelity"] = trigger ? "approximate" : "faithful" }
    try rejected { $0["fidelity"] = "exact" }
    try rejected { $0["feltBoth"] = false }
    try rejected { $0["skipReason"] = "A reason on an answer that is not a skip." }
    try rejected { $0["gain"] = 1.5 }
    try rejected { $0["gain"] = -0.1 }
    try rejected { $0["answeredAt"] = "2020-01-01T00:00:00Z" }
    try rejected { $0["answeredAt"] = ISO8601DateFormatter().string(from:Date().addingTimeInterval(86400)) }
    try rejected { $0["choice"] = "maybe" }
    try rejected { $0.removeValue(forKey:"pairSHA256") }
    try rejected { $0.removeValue(forKey:"gain") }
    let confirmedSkip = try phoneAnswer(session,choice:"skip",feltBoth:true,at:root)
    #expect(throws:StudioError.self) { try session.record(answerFile:confirmedSkip) }
    let text = root.appendingPathComponent("notes.json")
    try Data("not an answer".utf8).write(to:text)
    #expect(throws:StudioError.self) { try session.record(answerFile:text) }
    #expect(throws:(any Error).self) { try session.record(answerFile:root.appendingPathComponent("missing.json")) }
    // No pair has been prepared for the session that was opened first.
    let early = try phoneAnswer(session,choice:"A",feltBoth:true,at:root)
    #expect(throws:StudioError.self) { try unprepared.record(answerFile:early) }
    // Usage errors: a file together with a typed answer.
    #expect(throws:StudioError.self) {
        try Engine.run(["calibrate","answer",folder.path,"--from-file",early.path,"--trial","1","--choice","A"])
    }
    #expect(throws:StudioError.self) { try Engine.run(["calibrate","answer",folder.path,"--from-file",early.path,"--felt-both"]) }
    #expect(!FileManager.default.fileExists(atPath:folder.appendingPathComponent("answer-01.json").path))

    // The gain is held for the session: a later answer at another gain is refused.
    let second = try session.record(answerFile:early).preparePair()
    let louder = try phoneAnswer(second,choice:"B",feltBoth:true,at:root) { $0["gain"] = 0.5 }
    #expect(throws:StudioError.self) { try second.record(answerFile:louder) }
    let hostSkip = try phoneAnswer(second,choice:"skip",feltBoth:false,at:root) { $0["gain"] = 0.5 }
    let third = try second.record(answerFile:hostSkip).preparePair()
    #expect(third.completed == 2 && third.lastHostedAnswer?.gain == 0.5)

    // A pair file changed on the Mac: the phone hashed what it was given, and the session refuses it.
    let good = try phoneAnswer(third,choice:"A",feltBoth:true,at:root)
    let a = try #require(try FileManager.default.contentsOfDirectory(at:third.pairFolder,includingPropertiesForKeys:nil)
        .first { $0.lastPathComponent.hasPrefix("A.") })
    let original = try Data(contentsOf:a)
    var altered = original
    altered[altered.count/2] ^= 0x01
    try altered.write(to:a)
    let stale = try phoneAnswer(third,choice:"A",feltBoth:true,at:root)
    #expect(throws:StudioError.self) { try third.record(answerFile:stale) }
    #expect(throws:StudioError.self) { try third.record(answerFile:good) }
    #expect(throws:StudioError.self) { try Engine.run(["calibrate","answer",folder.path,"--from-file",good.path]) }
    try original.write(to:a)
    #expect(throws:StudioError.self) { try third.record(answerFile:stale) }
    #expect(try third.record(answerFile:good).completed == 3)
}

@Test func calibrationOperatorSessionsTakeTheHostConfirmation() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let folder = root.appendingPathComponent("Operator")
    // A validation fixture only: the answers below are synthetic and are deleted with the folder.
    let plan = try CalibrationPlan(project:Project(),mode:.operatorReported,model:"Validation fixture",seed:73,repetitions:2)
    var session = try CalibrationSession.create(plan,at:folder)
    for _ in 1...8 {
        session = try session.preparePair()
        let unconfirmed = try phoneAnswer(session,choice:"tie",feltBoth:false,at:root)
        #expect(throws:StudioError.self) { try session.record(answerFile:unconfirmed) }
        session = try session.record(answerFile:phoneAnswer(session,choice:session.completed % 2 == 0 ? "A" : "B",feltBoth:true,at:root))
        #expect(session.lastHostedAnswer?.feltBoth == true && session.lastHostedAnswer?.app == CalibrationSession.hostApp)
    }
    let reopened = try CalibrationSession(opening:folder)
    #expect(reopened.isComplete && reopened.approximateAnswers == 6)
    var matching = Project()
    matching.bench.states = StateMix()
    let adjustments = try reopened.adjustments(for:matching)
    #expect(adjustments.filter { $0.axis != .materialForce }.allSatisfy { $0.blockedReason != nil })
    #expect(throws:StudioError.self) { try reopened.applying([.heartbeatCarrier],to:matching) }
    for row in try reopened.results() where row.axis != .materialForce {
        // Approximate answers never select a setting, even in operator mode.
        #expect(row.chosen == nil && row.approximate == 2 && row.lowVotes+row.highVotes == 0)
    }
    // A stored host record that contradicts its trial is refused on reopening.
    let first = folder.appendingPathComponent("answer-01.json")
    let text = try String(contentsOf:first,encoding:.utf8)
    let head = try #require(text.range(of:"\"host\""))
    let noConfirmation = text.replacingOccurrences(of:"\"feltBoth\" : true",with:"\"feltBoth\" : false",
                                                    range:head.upperBound..<text.endIndex)
    try Data(noConfirmation.utf8).write(to:first)
    #expect(throws:StudioError.self) { try CalibrationSession(opening:folder) }
    let swapped = text.contains("\"faithful\"") ? text.replacingOccurrences(of:"\"faithful\"",with:"\"approximate\"")
                                               : text.replacingOccurrences(of:"\"approximate\"",with:"\"faithful\"")
    try Data(swapped.utf8).write(to:first)
    #expect(throws:StudioError.self) { try CalibrationSession(opening:folder) }
}

// MARK: Review bundles

private let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/replay.hapticreview")

private let exampleFolder = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")

@Test func directionalTravelRevealsOppositeOffsetsWithoutInventingPairedSamples() throws {
    let source = exampleFolder.appendingPathComponent("Travel.hapticreview")
    let legacy = try DeviceReview.inspectCommand([source.path,"--json"])
    #expect(!legacy.contains("directional") && !legacy.contains("predicted"))
    let report = try DeviceReview.inspect(source,directions:true)
    let sweep = try #require(report.sweeps.first)
    let analysis = try #require(sweep.directional)
    #expect(analysis.pairedZones == 8 && analysis.gaps == 1 && analysis.duplicateTimes == 1)
    #expect(analysis.gapLimitSeconds == 0.1 && analysis.zones.count == 10)
    #expect(sweep.sampleCount == 22 && sweep.longestGapSeconds == 0.25)
    #expect(analysis.zones.map(\.pull.samples).reduce(0,+) == 9)
    #expect(analysis.zones.map(\.release.samples).reduce(0,+) == 9)
    #expect(analysis.zones.map(\.hold.samples).reduce(0,+) == 1)
    #expect(analysis.zones.map(\.unknown.samples).reduce(0,+) == 3)
    for zone in analysis.zones {
        let original = sweep.zones[zone.id]
        let total = zone.pull.samples + zone.release.samples + zone.hold.samples + zone.unknown.samples
        #expect(total == original.samples)
        if (1...8).contains(zone.id) {
            #expect(original.meanDifference == 0)
            #expect(zone.pull.meanDifference == 0.0625 && zone.release.meanDifference == -0.0625)
            #expect(zone.pullMinusRelease == 0.125 && zone.release.peakAbsoluteDifference == 0.0625)
        } else {
            #expect(zone.pullMinusRelease == nil)
        }
    }
    #expect(analysis.zones[9].release.meanDifference == nil)
    #expect(analysis.zones[0].pull.peakAbsoluteDifference == nil)
    #expect(try DeviceReview.inspectCommand([source.path,"--directions","--json"]) == report.json())
    #expect(try DeviceReview.inspectCommand([source.path,"--directions"]).contains("8/10 zones with both directions"))
}

@Test func directionalTravelClassifiesArrivalAndRestartsAtDiscontinuities() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("direction.hapticreview")
    try FileManager.default.copyItem(at:exampleFolder.appendingPathComponent("Travel.hapticreview"),to:bundle)
    let path = "travel.json"
    let original = try Data(contentsOf:bundle.appendingPathComponent(path))
    var sweep = try #require(JSONSerialization.jsonObject(with:original) as? [String:Any])
    sweep["samples"] = [
        ["time":4.0,"value":0.0,"armPosition":0.4],
        ["time":4.1,"value":0.5,"armPosition":0.75],  // Pull despite a negative offset. Midpoint rounds up.
        ["time":4.1,"value":0.25,"armPosition":0.25], // Unknown. Next sample starts a fresh segment.
        ["time":4.15,"value":0.5,"armPosition":0.5],
        ["time":4.2501,"value":1.0,"armPosition":0.9],
        ["time":4.3,"value":1.0,"armPosition":0.3],   // Finger held despite arm movement.
        ["time":4.31,"value":0.5,"armPosition":0.25]
    ]
    try replace(path,in:bundle,with:JSONSerialization.data(withJSONObject:sweep))
    let result = try #require(DeviceReview.inspect(bundle,directions:true).sweeps.first?.directional)
    #expect(result.gaps == 1 && result.duplicateTimes == 1 && result.pairedZones == 1)
    let middle = result.zones[5]
    #expect(middle.pull.samples == 2 && middle.pull.meanDifference == -0.125)
    #expect(middle.release.samples == 1 && middle.release.meanDifference == 0.25)
    #expect(middle.pullMinusRelease == -0.375)
    #expect(result.zones[9].unknown.samples == 1 && result.zones[9].hold.samples == 1)
    #expect(result.zones[2].unknown.samples == 1 && result.zones[2].release.samples == 0)
    #expect(result.zones[4].hold.meanDifference == nil && result.zones[4].unknown.samples == 0)
    try Data("[]".utf8).write(to:bundle.appendingPathComponent(path))
    #expect(throws:StudioError.self) { try DeviceReview.inspectCommand([bundle.path,"--directions"]) }
}

@Test func directionalTravelComparesTheExactExportAndRejectsAmbiguousArguments() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let source = exampleFolder.appendingPathComponent("Travel.hapticreview")
    let rules = exampleFolder.appendingPathComponent("Press.hapticrules")
    let project = try Project.read(Data(contentsOf:rules))
    let comparison = try DeviceReview.comparePress(project)
    let exported = try Engine.trigger(project)
    #expect(comparison.current.triggerSHA256 == hex(exported))
    #expect(comparison.current.strengths == (try project.bench.press?.compile(project.bench.materials).map(\.strength)))
    #expect(comparison.preferences == nil && comparison.proposed == nil && comparison.changedZones == nil)
    let args = [source.path,"--rules",rules.path]
    let json = try DeviceReview.inspectCommand(args+["--json"])
    let report = try JSONDecoder().decode(DeviceReview.TravelReport.self,from:Data(json.utf8))
    #expect(report.predicted == comparison && report.sweeps.first?.directional != nil)
    #expect(try DeviceReview.inspectCommand([source.path,"--json","--rules",rules.path,"--directions"]) == json)
    let first = try #require(report.sweeps.first)
    #expect(comparison.current.match(first) == .unavailable)
    let bundle = root.appendingPathComponent("clip.hapticreview")
    try FileManager.default.copyItem(at:source,to:bundle)
    let data = try Data(contentsOf:bundle.appendingPathComponent("travel.json"))
    var sweep = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
    for digest in [hex(exported),hex(Data())] {
        sweep["clipSHA256"] = digest
        try replace("travel.json",in:bundle,with:JSONSerialization.data(withJSONObject:sweep))
        var manifest = try manifestObject(bundle)
        var studio = try #require(manifest["studio"] as? [String:Any])
        studio["clipHashes"] = [first.clipName:digest]
        manifest["studio"] = studio
        try write(manifest,to:bundle)
        let checked = try #require(DeviceReview.inspect(bundle,directions:true).sweeps.first)
        let expected: DeviceReview.PredictedPress.ClipMatch = digest == hex(exported) ? .matches : .differs
        #expect(comparison.current.match(checked) == expected)
        #expect(try DeviceReview.inspectCommand([bundle.path,"--rules",rules.path]).contains("vs sweep clip · \(expected.rawValue)"))
    }
    for extra in [["--session",root.path],["--directions","--directions"],["--rules"],
                  ["--json","--json"],["--rules","--json"],["--rules",rules.path,"--rules",rules.path],
                  ["--session",""],["--apply"],["--rules",exampleFolder.appendingPathComponent("Sample.hapticrules").path]] {
        #expect(throws:StudioError.self) { try DeviceReview.inspectCommand([source.path]+extra) }
    }
}

private func manifestObject(_ bundle: URL) throws -> [String:Any] {
    let data = try Data(contentsOf:bundle.appendingPathComponent("manifest.json"))
    return try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
}

private func write(_ manifest: [String:Any], to bundle: URL) throws {
    try JSONSerialization.data(withJSONObject:manifest,options:[.prettyPrinted,.sortedKeys])
        .write(to:bundle.appendingPathComponent("manifest.json"))
}

/// Replaces a payload file and brings its manifest entry up to date, so only the content is wrong.
private func replace(_ path: String, in bundle: URL, with data: Data) throws {
    try data.write(to:bundle.appendingPathComponent(path))
    var manifest = try manifestObject(bundle)
    var files = try #require(manifest["files"] as? [[String:Any]])
    let index = try #require(files.firstIndex { $0["path"] as? String == path })
    files[index]["bytes"] = data.count
    files[index]["sha256"] = hex(data)
    manifest["files"] = files
    try write(manifest,to:bundle)
}

@Test func editorReportsAndDrivesPreserveFilesInsideLinkedReviewFolders() async throws {
    let fm = FileManager.default
    let root = try scratch()
    defer { try? fm.removeItem(at: root) }
    let bundle = root.appendingPathComponent("Travel.hapticreview", isDirectory: true)
    try fm.copyItem(at: fixture, to: bundle)
    let review = try DeviceReview.inspect(bundle)
    let rules = root.appendingPathComponent("Bench.hapticrules")
    let author = try Project().encoded()
    try author.write(to: rules)
    var history = try HistoryTimeline(data: author, tool: Studio.cli)
    history.enable()
    let pin = try HistoryReference.make(file: bundle, relativeTo: rules, kind: "review", role: "reference")
    try history.link(pin)
    try history.undo()
    try history.encoded().write(to: rules)
    let sweeps = bundle.appendingPathComponent("sweeps", isDirectory: true)
    let via = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: via, withDestinationURL: sweeps)
    let report = Data("{}".utf8)
    let nested = sweeps.appendingPathComponent("sweep-01.json")
    for file in [bundle.appendingPathComponent("ratings.json"), nested, via.appendingPathComponent(nested.lastPathComponent)] {
        let bytes = try Data(contentsOf: file)
        await #expect(throws: StudioError.self) {
            try await Engine.writeEditorExport(to: file, document: { (rules, nil) }) { staged in
                try report.write(to: staged)
            }
        }
        #expect(try Data(contentsOf: file) == bytes)
    }
    // Additional media in the same pinned folder, reached via the subfolder alias.
    let drive = sweeps.appendingPathComponent("Preview.s8")
    try report.write(to: drive)
    #expect(throws: StudioError.self) {
        try Engine.run(["render", rules.path, "--out", via.appendingPathComponent("Preview.s8").path])
    }
    #expect(try Data(contentsOf: drive) == report)
    #expect(pin.status(relativeTo: rules) == "current")
    #expect(try DeviceReview.inspect(bundle) == review)

    // A nearby directory with the same prefix remains a valid output.
    let sibling = root.appendingPathComponent("Travel.hapticreview-copy", isDirectory: true)
    try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
    let output = sibling.appendingPathComponent(nested.lastPathComponent)
    try Data().write(to: output)
    try await Engine.writeEditorExport(to: output, document: { (rules, nil) }) { staged in
        try report.write(to: staged)
    }
    #expect(try Data(contentsOf: output) == report)
}

@Test func triggerSweepInspectionSharesThePhoneValidationWithoutWritingHistory() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("test.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:bundle)
    let report = try DeviceReview.inspect(bundle)
    let first = try #require(report.sweeps.first)
    #expect(report.sweeps.count == 1 && first.sampleCount == 120)
    #expect(first.coveredZones == 10 && first.zones.map(\.samples).reduce(0,+) == 120)
    #expect(abs(first.spanSeconds - 1.19) < 1e-10 && abs(first.longestGapSeconds - 0.01) < 1e-10)
    #expect(first.triggerGain == 0.25 && first.zones[2].requestedResistance == 1)
    #expect(first.zones[0].requestedResistance == 0)
    let output = try DeviceReview.inspectCommand([bundle.path,"--json"])
    #expect(try JSONDecoder().decode(DeviceReview.TravelReport.self,from:Data(output.utf8)) == report)
    #expect(try DeviceReview.inspectCommand([bundle.path,"--json"]) == output)
    #expect(try DeviceReview.inspectCommand([bundle.path]).contains("10/10 zones"))
    #expect(throws:StudioError.self) { try DeviceReview.inspectCommand([]) }
    #expect(throws:StudioError.self) { try DeviceReview.inspectCommand([bundle.path,"--out"]) }
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path) == ["test.hapticreview"])
    try Data("[]".utf8).write(to:bundle.appendingPathComponent("ratings.json"))
    #expect(throws:StudioError.self) { try DeviceReview.inspect(bundle) }
}

@Test func triggerSweepInspectionKeepsMissingZonesAndSignedDifferences() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("sparse.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:bundle)
    let path = "sweeps/sweep-01.json"
    let original = try Data(contentsOf:bundle.appendingPathComponent(path))
    var sweep = try #require(JSONSerialization.jsonObject(with:original) as? [String:Any])
    sweep["samples"] = [
        ["time":4.0,"value":0.0,"armPosition":0.2],
        ["time":4.0,"value":0.0,"armPosition":0.0],
        ["time":4.2,"value":1.0,"armPosition":0.7]
    ]
    try replace(path,in:bundle,with:JSONSerialization.data(withJSONObject:sweep))
    let first = try #require(DeviceReview.inspect(bundle).sweeps.first)
    #expect(first.coveredZones == 2 && first.zones.count == 10)
    #expect(first.zones[0].samples == 2 && first.zones[0].meanDifference == -0.1)
    #expect(first.zones[0].peakAbsoluteDifference == 0.2)
    #expect(first.zones[9].samples == 1 && first.zones[9].meanFinger == 1)
    #expect(first.zones[5].samples == 0 && first.zones[5].meanFinger == nil && first.zones[5].meanArm == nil)
    #expect(first.zones[5].meanDifference == nil && first.zones[5].peakAbsoluteDifference == nil)
    #expect(abs(first.spanSeconds - 0.2) < 1e-10 && first.longestGapSeconds == first.spanSeconds)
    #expect(abs(first.peakAbsoluteDifference - 0.3) < 1e-10)
}

@Test func deviceReviewUsesObservedSweepDurationForInspectionAndHistory() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("offset.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:bundle)
    let path = "sweeps/sweep-01.json"
    let original = try Data(contentsOf:bundle.appendingPathComponent(path))
    var sweep = try #require(JSONSerialization.jsonObject(with:original) as? [String:Any])
    let cases: [(times:[Double],span:Double,gap:Double)] = [
        ([4,4,4.2],0.2,0.2), ([0,0.125,0.5],0.5,0.375),
        ([2048,2048.125,2048.5],0.5,0.375), ([42],0,0), ([42,42],0,0)
    ]
    for (i, sample) in cases.enumerated() {
        sweep["samples"] = sample.times.map { ["time":$0,"value":0.5,"armPosition":0.25] }
        try replace(path,in:bundle,with:JSONSerialization.data(withJSONObject:sweep))
        let json = try DeviceReview.inspectCommand([bundle.path,"--json"])
        let report = try JSONDecoder().decode(DeviceReview.TravelReport.self,from:Data(json.utf8))
        let observed = try #require(report.sweeps.first)
        #expect(abs(observed.spanSeconds - sample.span) < 1e-10)
        #expect(abs(observed.longestGapSeconds - sample.gap) < 1e-10)
        let text = try DeviceReview.inspectCommand([bundle.path])
        #expect(text.contains(String(format:"duration %.4f s",sample.span)))

        let history = root.appendingPathComponent("run-\(i).jsonl")
        _ = try DeviceReview.run([bundle.path,"--out",history.path])
        let rows = try StudioBench.read(Data(contentsOf:history))
        let duration = try #require(rows.first { $0.metric == "haptic.review.sweep.duration[Weapon trigger, right]" })
        #expect(duration.unit == "s" && duration.value == observed.spanSeconds)
        #expect(try StudioBench.board(rows).count == rows.count)
    }
}

@Test func triggerSweepInspectionRejectsOversizedManifestTotals() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let bundle = root.appendingPathComponent("oversized.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:bundle)
    var manifest = try manifestObject(bundle)
    var files = try #require(manifest["files"] as? [[String:Any]])
    files[1]["bytes"] = Int.max
    manifest["files"] = files
    try write(manifest,to:bundle)
    #expect(throws:StudioError.self) { try DeviceReview.inspect(bundle) }
}

@Test func deviceReviewImportsThePhoneFixtureAsBenchRecords() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let before = try Data(contentsOf:fixture.appendingPathComponent("manifest.json"))
    let manifest = try manifestObject(fixture)
    let files = try #require(manifest["files"] as? [[String:Any]])
    let capture = try #require(manifest["captureId"] as? String)
    let id = try #require(UUID(uuidString:capture))
    let history = root.appendingPathComponent(".bench/history.jsonl")
    let result = try DeviceReview.importBundle(fixture,history:history)
    #expect(result == DeviceReview.Imported(captureID:id,ratings:1,sweeps:1,comparisons:0,records:13,history:history))
    let rows = try StudioBench.read(Data(contentsOf:history))
    #expect(rows.count == 13)
    #expect(rows.allSatisfy { $0.gate == "device-review" && $0.runID == id && $0.tool == Studio.cli
        && $0.gitCommit == "unknown" && $0.dirty && $0.date == "2026-12-11T14:40:00.000Z" && $0.seed == 0 })
    #expect(rows.allSatisfy { $0.machine.model == "iPhone0,0" && $0.machine.chip == "Synthetic"
        && $0.machine.os == "iOS 27.0.0" && $0.machine.configuration == "Haptic Preview 0.1.0 (1)" })
    #expect(Set(rows.map(\.machine.id)).count == 1)
    func row(_ metric: String) throws -> StudioBench.Record { try #require(rows.first { $0.metric == metric }) }
    // Every payload file is recorded with the size and SHA-256 that were verified.
    for file in files {
        let path = try #require(file["path"] as? String)
        let data = try Data(contentsOf:fixture.appendingPathComponent(path))
        let entry = try row("haptic.review.file.bytes[\(path)]")
        #expect(entry.hash == hex(data) && entry.hash == file["sha256"] as? String)
        #expect(entry.value == Double(data.count) && entry.better == "exact" && entry.unit == "bytes")
    }
    let clip = String(repeating:"0",count:64)
    #expect(try row("haptic.review.rating.felt[example, native]").value == 1)
    #expect(try row("haptic.review.rating.strength[example, native]").value == 3)
    #expect(try row("haptic.review.rating.match[example, native]").value == 4)
    // A native rating was played at the haptic gain, not the trigger gain.
    #expect(try row("haptic.review.rating.gain[example, native]").value == 1)
    #expect(rows.filter { $0.metric.contains(".rating.") }.allSatisfy { $0.hash == clip })
    // The sweep was recorded against a preset, which has no file and so no hash.
    let sweep = rows.filter { $0.metric.contains(".sweep.") }
    #expect(sweep.count == 7 && sweep.allSatisfy { $0.hash == nil })
    #expect(try row("haptic.review.sweep.samples[Weapon trigger, right]").value == 120)
    #expect(abs(try row("haptic.review.sweep.duration[Weapon trigger, right]").value-1.19) < 1e-9)
    #expect(try row("haptic.review.sweep.gain[Weapon trigger, right]").value == 0.25)
    #expect(try row("haptic.review.sweep.designedPeak[Weapon trigger, right]").value == 1)
    let finger = try row("haptic.review.sweep.fingerTravel[Weapon trigger, right]").value
    let arm = try row("haptic.review.sweep.armTravel[Weapon trigger, right]").value
    let lag = try row("haptic.review.sweep.peakLag[Weapon trigger, right]").value
    #expect(finger > 0.9 && finger <= 1 && arm > 0 && arm <= 1 && lag > 0 && lag < 1)
    // The records fit the shared report and can never raise a regression.
    let board = try StudioBench.board(rows)
    #expect(board.regressions == 0 && board.count == 13 && board.markdown.contains("device-review"))

    // A bundle is stored once; a second import changes nothing.
    let stored = try Data(contentsOf:history)
    #expect(throws:StudioError.self) { try DeviceReview.importBundle(fixture,history:history) }
    #expect(throws:StudioError.self) { try DeviceReview.run([fixture.path,"--out",history.path]) }
    #expect(try Data(contentsOf:history) == stored)
    // The command line writes the same records to another history.
    let other = root.appendingPathComponent("other.jsonl")
    let output = try DeviceReview.run([fixture.path,"--out",other.path])
    #expect(output.contains("13 records") && output.contains("gate device-review"))
    #expect(try Data(contentsOf:other) == stored)
    #expect(throws:StudioError.self) { try DeviceReview.run([]) }
    #expect(throws:StudioError.self) { try DeviceReview.run([fixture.path,"--project",other.path]) }
    #expect(throws:StudioError.self) { try DeviceReview.run([fixture.path,"--out",root.appendingPathComponent("h.json").path]) }
    #expect(try Data(contentsOf:fixture.appendingPathComponent("manifest.json")) == before)
}

@Test func deviceReviewNeverStoresHistoryInsideItsInput() throws {
    let root = try scratch(), fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let copy = root.appendingPathComponent("Room.hapticreview", isDirectory: true)
    try fm.copyItem(at: fixture, to: copy)
    let sweeps = copy.appendingPathComponent("sweeps", isDirectory: true)
    // A forward-compatible payload can itself be a valid empty history.
    let payload = sweeps.appendingPathComponent("history.jsonl")
    try Data().write(to: payload)
    var manifest = try manifestObject(copy)
    var files = try #require(manifest["files"] as? [[String:Any]])
    files.append(["path":"sweeps/history.jsonl","role":"future","bytes":0,"sha256":hex(Data())])
    manifest["files"] = files
    try write(manifest, to: copy)
    let manifestData = try Data(contentsOf: copy.appendingPathComponent("manifest.json"))
    let original = try fm.subpathsOfDirectory(atPath: copy.path).sorted()
    let sibling = root.appendingPathComponent("Room.hapticreview-copy", isDirectory: true)
    try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
    let alias = sibling.appendingPathComponent(".bench", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: sweeps)

    // The Mac panel appends .bench/history.jsonl to the selected folder.
    for history in [copy.appendingPathComponent(".bench/history.jsonl"),
                    alias.appendingPathComponent("new/log/history.jsonl"),
                    alias.appendingPathComponent("history.jsonl")] {
        #expect(throws: StudioError.self) { try DeviceReview.importBundle(copy, history: history) }
    }
    #expect(throws: StudioError.self) { try DeviceReview.run([copy.path, "--out", payload.path]) }
    #expect(try Data(contentsOf: payload).isEmpty)
    #expect(try fm.subpathsOfDirectory(atPath: copy.path).sorted() == original)
    #expect(try Data(contentsOf: copy.appendingPathComponent("manifest.json")) == manifestData)

    // Similar names and an ordinary alias outside the source remain usable.
    let via = root.appendingPathComponent("outside")
    try fm.createSymbolicLink(at: via, withDestinationURL: sibling)
    let history = via.appendingPathComponent("results/log/history.jsonl")
    #expect(try DeviceReview.importBundle(copy, history: history).records == 14)
    let rows = try StudioBench.read(Data(contentsOf: sibling.appendingPathComponent("results/log/history.jsonl")))
    #expect(rows.count == 14)
    #expect(rows.contains { $0.metric == "haptic.review.file.bytes[sweeps/history.jsonl]" && $0.hash == hex(Data()) })
}

@Test func deviceReviewRejectsTamperedBundles() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let history = root.appendingPathComponent("history.jsonl")
    var number = 0
    /// Copies the fixture, applies one change and expects the whole bundle to be refused with `words` in the message.
    func rejected(_ words: String..., change: (URL) throws -> Void) throws {
        number += 1
        let copy = root.appendingPathComponent("case-\(number).hapticreview")
        try FileManager.default.copyItem(at:fixture,to:copy)
        try change(copy)
        do {
            _ = try DeviceReview.importBundle(copy,history:history)
            Issue.record("Case \(number) was accepted.")
        } catch let error as StudioError {
            for word in words { #expect(error.message.contains(word),"Case \(number): \(error.message)") }
        }
        #expect(!FileManager.default.fileExists(atPath:history.path))
    }
    func edit(_ bundle: URL, _ change: (inout [String:Any]) throws -> Void) throws {
        var manifest = try manifestObject(bundle)
        try change(&manifest)
        try write(manifest,to:bundle)
    }
    func ratings(_ bundle: URL, _ change: (inout [String:Any]) -> Void) throws {
        let data = try Data(contentsOf:bundle.appendingPathComponent("ratings.json"))
        var rows = try #require(JSONSerialization.jsonObject(with:data) as? [[String:Any]])
        change(&rows[0])
        try replace("ratings.json",in:bundle,with:JSONSerialization.data(withJSONObject:rows))
    }
    func sweep(_ bundle: URL, _ change: (inout [String:Any]) -> Void) throws {
        let data = try Data(contentsOf:bundle.appendingPathComponent("sweeps/sweep-01.json"))
        var item = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        change(&item)
        try replace("sweeps/sweep-01.json",in:bundle,with:JSONSerialization.data(withJSONObject:item))
    }

    // One changed byte with the size kept: the SHA-256 no longer matches.
    try rejected("ratings.json","SHA-256") { bundle in
        let url = bundle.appendingPathComponent("ratings.json")
        var data = try Data(contentsOf:url)
        let at = try #require(data.firstIndex(of:UInt8(ascii:"3")))
        data[at] = UInt8(ascii:"5")
        try data.write(to:url)
    }
    try rejected("sweeps/sweep-01.json","SHA-256") { bundle in
        let url = bundle.appendingPathComponent("sweeps/sweep-01.json")
        var data = try Data(contentsOf:url)
        data[data.count-40] ^= 0x01
        try data.write(to:url)
    }
    try rejected("bytes") { bundle in
        let url = bundle.appendingPathComponent("sweeps/sweep-01.json")
        try Data(contentsOf:url).dropLast(1).write(to:url)
    }
    try rejected("missing") { try FileManager.default.removeItem(at:$0.appendingPathComponent("ratings.json")) }
    try rejected("manifest.json") { try FileManager.default.removeItem(at:$0.appendingPathComponent("manifest.json")) }
    try rejected("manifest.json") { try Data("{".utf8).write(to:$0.appendingPathComponent("manifest.json")) }
    // A newer version is refused with both versions named.
    try rejected("version 2","version 1") { try edit($0) { $0["formatVersion"] = 2 } }
    try rejected("manifest.json") { try edit($0) { $0["formatVersion"] = 0 } }
    try rejected("io.github.theisegoria.facecapture",DeviceReview.format) {
        try edit($0) { $0["format"] = "io.github.theisegoria.facecapture" }
    }
    try rejected("outside") { bundle in
        try edit(bundle) { manifest in
            var files = try #require(manifest["files"] as? [[String:Any]])
            files[0]["path"] = "../ratings.json"
            manifest["files"] = files
        }
    }
    try rejected("twice") { bundle in
        try edit(bundle) { manifest in
            let files = try #require(manifest["files"] as? [[String:Any]])
            manifest["files"] = files+[files[0]]
        }
    }
    // A payload reached through a symbolic link is not part of the bundle.
    try rejected("missing") { bundle in
        let url = bundle.appendingPathComponent("ratings.json")
        let outside = root.appendingPathComponent("outside-\(UUID().uuidString).json")
        try FileManager.default.moveItem(at:url,to:outside)
        try FileManager.default.createSymbolicLink(at:url,withDestinationURL:outside)
    }
    // The manifest's own statements must agree with the documents.
    try rejected("counts") { bundle in
        try edit(bundle) { manifest in
            var studio = try #require(manifest["studio"] as? [String:Any])
            studio["ratingCount"] = 2
            manifest["studio"] = studio
        }
    }
    try rejected("clip hashes") { bundle in
        try edit(bundle) { manifest in
            var studio = try #require(manifest["studio"] as? [String:Any])
            studio["clipHashes"] = ["example":String(repeating:"1",count:64),"Weapon trigger":""]
            manifest["studio"] = studio
        }
    }
    try rejected("clip hashes") { try ratings($0) { $0["clipSHA256"] = String(repeating:"a",count:64) } }
    // Well-formed files with values no phone would write, hashes brought up to date.
    try rejected("rating","out of range") { try ratings($0) { $0["strength"] = 9 } }
    try rejected("rating","out of range") { try ratings($0) { $0["mode"] = "speaker" } }
    try rejected("rating","out of range") { try ratings($0) { $0["clipSHA256"] = "ABC" } }
    try rejected("ratings.json","cannot be read") { try ratings($0) { $0.removeValue(forKey:"felt") } }
    try rejected("sweep","out of range") { try sweep($0) { $0["side"] = "middle" } }
    try rejected("sweep","out of range") { try sweep($0) { $0["triggerGain"] = 4 } }
    try rejected("sweep","out of range") { try sweep($0) { $0["designedResistance"] = [0,1] } }
    try rejected("sweep","out of range") { try sweep($0) { $0["samples"] = [[String:Any]]() } }
    try rejected("sweep","out of range") { item in
        try sweep(item) {
            $0["samples"] = [["time":0.5,"armPosition":0.1,"value":0.1,"status":"x"],
                             ["time":0.1,"armPosition":0.1,"value":0.1,"status":"x"]]
        }
    }
    try rejected("bundle folder") { bundle in
        try FileManager.default.removeItem(at:bundle)
        try Data("flat".utf8).write(to:bundle)
    }
    // The untouched copy still imports, so the cases above failed for their own reasons.
    let copy = root.appendingPathComponent("intact.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:copy)
    #expect(try DeviceReview.importBundle(copy,history:history).records == 13)
}

@Test func deviceReviewNumbersRepeatedRatingsAndKeepsUnknownFilesHashed() throws {
    let root = try scratch()
    defer { try? FileManager.default.removeItem(at:root) }
    let copy = root.appendingPathComponent("twice.hapticreview")
    try FileManager.default.copyItem(at:fixture,to:copy)
    let data = try Data(contentsOf:copy.appendingPathComponent("ratings.json"))
    var rows = try #require(JSONSerialization.jsonObject(with:data) as? [[String:Any]])
    var later = rows[0]
    later["id"] = UUID().uuidString
    later["ratedAt"] = "2026-12-11T14:45:00Z"
    later["strength"] = 5
    later["mode"] = "trigger"
    var again = later
    again["id"] = UUID().uuidString
    again["ratedAt"] = "2026-12-11T14:50:00Z"
    again["strength"] = 2
    rows += [later,again]
    try replace("ratings.json",in:copy,with:JSONSerialization.data(withJSONObject:rows))
    // A file with a role this importer does not know is still checked and recorded by hash.
    let extra = Data("future payload".utf8)
    try extra.write(to:copy.appendingPathComponent("extra.bin"))
    var manifest = try manifestObject(copy)
    var files = try #require(manifest["files"] as? [[String:Any]])
    files.append(["path":"extra.bin","role":"future","bytes":extra.count,"sha256":hex(extra)])
    manifest["files"] = files
    var studio = try #require(manifest["studio"] as? [String:Any])
    studio["ratingCount"] = 3
    manifest["studio"] = studio
    manifest["futureField"] = ["kept":"ignored"]
    try write(manifest,to:copy)
    let history = root.appendingPathComponent("history.jsonl")
    #expect(try DeviceReview.importBundle(copy,history:history).records == 13+8+1)
    let stored = try StudioBench.read(Data(contentsOf:history))
    func value(_ metric: String) throws -> Double { try #require(stored.first { $0.metric == metric }).value }
    #expect(try value("haptic.review.rating.strength[example, native]") == 3)
    #expect(try value("haptic.review.rating.strength[example, trigger]") == 5)
    #expect(try value("haptic.review.rating.strength[example, trigger, 2]") == 2)
    // A trigger rating was played at the trigger gain.
    #expect(try value("haptic.review.rating.gain[example, trigger]") == 0.25)
    #expect(stored.first { $0.metric == "haptic.review.file.bytes[extra.bin]" }?.hash == hex(extra))
    _ = try StudioBench.board(stored)
    try extra.dropLast(1).write(to:copy.appendingPathComponent("extra.bin"))
    #expect(throws:StudioError.self) { try DeviceReview.importBundle(copy,history:root.appendingPathComponent("b.jsonl")) }
}
