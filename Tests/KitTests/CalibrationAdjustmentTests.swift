import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("preference-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

private func rules() -> Project {
    var project = Project()
    project.bench.states = StateMix()
    var action = PressAction(material:"wood")
    action.yieldForceN = 1400
    action.depthTableM = [0,2,7,16,29,49,75,106,141,180].map { Double($0)/1e6 }
    project.bench.press = action
    project.bench.eventTag = "existing"
    return project
}

/// Synthetic order-aware votes exist only inside the temporary validation folder.
/// They test the operator path and are never a record of hardware use.
private func simulation(_ project: Project, at root: URL, rehearsal: Bool = false,
                        tie: CalibrationPlan.Axis? = nil) throws -> CalibrationSession {
    let plan = try CalibrationPlan(project:project, mode:rehearsal ? .rehearsal:.operatorReported,
                                   model:rehearsal ? nil:"Synthetic validation",seed:41,repetitions:2)
    var run = try CalibrationSession.create(plan, at:root.appendingPathComponent("Session"))
    for (i,pair) in plan.schedule.enumerated() {
        let choice: CalibrationSession.Choice = pair.axis == tie ? .tie : pair.highFirst ? .a : .b
        run = try run.preparePair().record(trial:i+1,choice:choice,feltBoth:!rehearsal)
    }
    return run
}

@Test func directionalTravelPreviewsOnlyApplicableSavedPreferences() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules()
    let run = try simulation(project,at:root)
    let compared = try DeviceReview.comparePress(project,session:run.folder)
    let candidate = try #require(compared.proposed)
    let applied = try run.applying([.materialForce],to:project)
    #expect(compared.sessionMode == .operatorReported)
    #expect(compared.preferences == (try run.adjustments(for:project)))
    #expect(candidate == (try DeviceReview.comparePress(applied).current))
    #expect(compared.current.fullResistanceN == 3000 && candidate.fullResistanceN != 3000)
    #expect(compared.current.triggerSHA256 != candidate.triggerSHA256)
    let changed = compared.current.strengths.indices.filter { compared.current.strengths[$0] != candidate.strengths[$0] }
    #expect(!changed.isEmpty && compared.changedZones == changed)

    // Already set, incompatible material geometry and clipped travel each have
    // their own reason. None should draw a second predicted set of strengths.
    var incompatible = project, capped = project
    incompatible.bench.press?.indenterRadiusM = 0.004
    capped.bench.press?.onYield = .hold
    for other in [applied,incompatible,capped] {
        let review = try DeviceReview.comparePress(other,session:run.folder)
        #expect(review.proposed == nil && review.changedZones == nil)
        let rows = try #require(review.preferences)
        #expect(rows.first { $0.axis == .materialForce }?.blockedReason != nil)
        #expect(rows.first { $0.axis == .pulseGap }?.chosen == 0.28)
    }
}

@Test func directionalTravelCommandIsReadOnlyAndNeverUnblindsAPartialRun() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules()
    var history = try HistoryTimeline(data:project.encoded(),tool:Studio.cli)
    history.enable()
    var edited = project
    edited.bench.press?.calibrationForceN = 5000
    try history.record(edited.encoded(),op:"Change resistance")
    let file = root.appendingPathComponent("Edited.hapticrules")
    let original = try history.encoded()
    try original.write(to:file)
    let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Travel.hapticreview")
    let run = try simulation(project,at:root)
    let answer = run.folder.appendingPathComponent("answer-01.json")
    let bytes = try Data(contentsOf:answer)
    let args = [fixture.path,"--rules",file.path,"--session",run.folder.path]
    let output = try DeviceReview.inspectCommand(args+["--json"])
    #expect(!output.contains(root.path) && !output.contains("Synthetic validation") && !output.contains("feltBoth"))
    let report = try JSONDecoder().decode(DeviceReview.TravelReport.self,from:Data(output.utf8))
    #expect(report.predicted?.current.fullResistanceN == 5000)
    #expect(report.predicted == (try DeviceReview.comparePress(edited,session:run.folder)))
    #expect(try DeviceReview.inspectCommand(args).contains("With saved material preference"))
    #expect(try Data(contentsOf:file) == original)
    #expect(try Data(contentsOf:answer) == bytes)
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path).sorted() == ["Edited.hapticrules","Session"])
    let partial = try CalibrationSession.create(CalibrationPlan(project:project,seed:4),at:root.appendingPathComponent("Partial"))
    #expect(throws:StudioError.self) { try DeviceReview.comparePress(project,session:partial.folder) }
    try Data("{}".utf8).write(to:answer)
    #expect(throws:(any Error).self) { try DeviceReview.inspectCommand(args) }
}

@Test func directionalTravelDoesNotPromotePracticeOrTiedMaterialVotes() throws {
    for rehearsal in [false,true] {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at:root) }
        let project = rules()
        let run = try simulation(project,at:root,rehearsal:rehearsal,tie:rehearsal ? nil:.materialForce)
        let compared = try DeviceReview.comparePress(project,session:run.folder)
        let rows = try #require(compared.preferences)
        #expect(compared.proposed == nil && compared.changedZones == nil)
        #expect(rows.first { $0.axis == .materialForce }?.chosen == nil)
        #expect(rows.filter { $0.blockedReason == nil }.count == (rehearsal ? 0 : 3))
    }
}

@Test func calibrationApplyIsAnExplicitUndoableEditWithNoSessionMetadata() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules()
    let run = try simulation(project, at:root)
    var history = try HistoryTimeline(data:project.encoded(),tool:Studio.cli)
    history.enable()
    let source = root.appendingPathComponent("Starting.hapticrules")
    let output = root.appendingPathComponent("Chosen.hapticrules")
    let original = try history.encoded()
    try original.write(to:source)
    let preview = try Engine.run(["calibrate","review",run.folder.path,"--rules",source.path])
    let rows = try #require(JSONSerialization.jsonObject(with:Data(preview.utf8)) as? [[String:Any]])
    #expect(rows.count == 4 && rows.allSatisfy { $0["blockedReason"] == nil && $0["chosen"] != nil })
    let command = ["calibrate","apply",run.folder.path,"--rules",source.path,"--out",output.path,"--axes"]
    for invalid in ["pulseGap,pulseGap","all","pulseGap,","missing"] {
        #expect(throws:StudioError.self) { try Engine.run(command+[invalid]) }
        #expect(!FileManager.default.fileExists(atPath:output.path))
    }
    let selected = "materialForce,yieldClick,heartbeatCarrier,pulseGap"
    _ = try Engine.run(command+[selected])
    #expect(throws:(any Error).self) { try Engine.run(command+[selected]) }
    #expect(try Data(contentsOf:source) == original)
    let saved = try Data(contentsOf:output)
    let visible = String(decoding:saved,as:UTF8.self)
    #expect(!visible.contains("Synthetic validation") && !visible.contains(run.folder.path))
    #expect(!visible.contains(run.plan.sessionID.uuidString) && !visible.contains("feltBoth"))
    var edited = try HistoryTimeline(data:saved,tool:Studio.cli)
    #expect(edited.enrolled && edited.steps.count == 1 && edited.undoName == "Apply Calibration Preferences")
    let tuned = try Project.read(edited.current)
    #expect(try tuned == run.applying(Set(CalibrationPlan.Axis.allCases),to:project))
    #expect(try tuned.bench.press?.calibrationForceN == run.plan.value(.materialForce,high:true))
    #expect(tuned.bench.press?.clickLevel == 0.65 && tuned.bench.press?.yieldForceN == 1400)
    #expect(tuned.bench.states?.carrierHz == 58 && tuned.bench.states?.gapFraction == 0.28)
    #expect(tuned.bench.press?.depthTableM == project.bench.press?.depthTableM && tuned.bench.eventTag == "existing")
    #expect(try run.adjustments(for:tuned).allSatisfy { $0.blockedReason != nil })
    try edited.undo()
    #expect(try Project.read(edited.current) == project)
    try edited.redo()
    #expect(try Project.read(edited.current) == tuned)
}

@Test func calibrationApplyChecksEachAxisAndRejectsChangedContext() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules(), run = try simulation(project,at:root)
    var target = project
    target.bench.states?.bpm = 154
    #expect(throws:StudioError.self) { try run.applying([.heartbeatCarrier,.yieldClick],to:target) }
    let clickOnly = try run.applying([.yieldClick],to:target)
    #expect(clickOnly.bench.states == target.bench.states && clickOnly.bench.press?.clickLevel == 0.65)
    #expect(clickOnly.bench.press?.calibrationForceN == target.bench.press?.calibrationForceN)
    target = project
    target.bench.press?.onYield = .hold
    #expect(throws:StudioError.self) { try run.applying([.yieldClick],to:target) }
    #expect(throws:StudioError.self) { try run.applying([.materialForce],to:target) }
    target = project
    target.bench.press?.yieldForceN = 1e8
    #expect(throws:StudioError.self) { try run.applying([.yieldClick],to:target) }
    for change in 0...5 {
        target = project
        switch change {
        case 0: target.bench.press?.material = "rubber"
        case 1: target.bench.materials[1].modulusGPa += 1
        case 2: target.bench.materials[1].poisson = 0.2
        case 3: target.bench.press?.indenterRadiusM = 0.004
        case 4: target.bench.press?.depthTableM?[3] = 15e-6
        default: target.bench.press = nil
        }
        #expect(throws:StudioError.self) { try run.applying([.materialForce],to:target) }
        let gapOnly = try run.applying([.pulseGap],to:target)
        #expect(gapOnly.bench.press == target.bench.press && gapOnly.bench.states?.carrierHz == 48)
    }
    #expect(throws:StudioError.self) { try run.applying([],to:project) }
    // Same trial count and pair hashes, but a vote was edited after review.
    let answer = run.folder.appendingPathComponent("answer-01.json")
    var item = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:answer)) as? [String:Any])
    item["choice"] = "tie"
    try JSONSerialization.data(withJSONObject:item).write(to:answer)
    #expect(try CalibrationSession(opening:run.folder).isComplete)
    #expect(throws:StudioError.self) { try run.applying([.pulseGap],to:project) }
}

@Test func calibrationApplyNeverPromotesPracticeTiesOrPartialSessions() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules()
    let partial = try CalibrationSession.create(CalibrationPlan(project:project,seed:3),
                                                at:root.appendingPathComponent("Incomplete"))
    #expect(throws:StudioError.self) { try partial.adjustments(for:project) }
    let rejected = try simulation(project,at:root,rehearsal:true)
    #expect(try rejected.adjustments(for:project).allSatisfy { $0.chosen == nil && $0.blockedReason != nil })
    #expect(throws:StudioError.self) { try rejected.applying([.materialForce],to:project) }
    let second = root.appendingPathComponent("Second")
    try FileManager.default.createDirectory(at:second,withIntermediateDirectories:false)
    let tied = try simulation(project,at:second,tie:.pulseGap)
    #expect(throws:StudioError.self) { try tied.applying([.materialForce,.pulseGap],to:project) }
    #expect(try tied.applying([.materialForce],to:project).bench.states == project.bench.states)
}

@Test func calibrationTunedBakeMatchesBlindedAlternativesAndIsolatesVoices() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = rules(), run = try simulation(project,at:root)
    let original = try Bake(project,isolatedState:.heartbeat).samples
    for axis in [CalibrationPlan.Axis.heartbeatCarrier,.pulseGap] {
        let changed = try run.applying([axis],to:project)
        let drive = try Bake(changed,isolatedState:.heartbeat)
        #expect(drive.samples != original)
        #expect(try Data(drive.samples.map(UInt8.init(bitPattern:))) == run.plan.stimulus(axis,high:true))
        #expect(try Bake(changed).samples != Bake(project).samples)
        for voice in [StateVoice.breathing,.proximity] {
            #expect(try Bake(changed,isolatedState:voice).samples == Bake(project,isolatedState:voice).samples)
        }
    }
    let changed = try run.applying([.yieldClick,.pulseGap],to:project)
    let action = try #require(changed.bench.press), base = try #require(project.bench.press)
    let before = try base.sweepDrive(project.bench.materials)
    let after = try action.sweepDrive(changed.bench.materials)
    #expect(try Engine.trigger(changed) == Engine.trigger(project))
    #expect(try CalibrationSession.encode(before.report) == CalibrationSession.encode(after.report))
    #expect(before.samples != after.samples)
    var batch = ProfileBatch(changed)
    batch.materials = ["wood"]
    batch.yieldClips = true
    batch.heartbeatBPM = [90]
    batch.breathsPerMinute = []
    batch.proximityPercent = []
    let library = root.appendingPathComponent("Profiles")
    _ = try Engine.bakeProfiles(batch,from:changed,to:library)
    let heartbeat = try Data(contentsOf:library.appendingPathComponent("heartbeat-090.wav"))
    let detent = try Data(contentsOf:library.appendingPathComponent("yield-0001.wav"))
    #expect(try heartbeat == Engine.actuatorClip(Bake(changed,isolatedState:.heartbeat)))
    #expect(detent == Engine.actuatorClip(samples:after.samples))
}

@Test func calibrationManualCLIValidatesNumbersAndResetsToLegacyEncoding() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at:root) }
    let source = root.appendingPathComponent("Rules.hapticrules")
    let press = root.appendingPathComponent("Press.hapticrules")
    let output = root.appendingPathComponent("Tuned.hapticrules")
    let base = try rules().encoded()
    try base.write(to:source)
    for (command,key,value) in [("states","--gap-fraction","0.36"),("states","--carrier-hz","nan"),
        ("states","--carrier-hz","39.95"),("press","--click-level","1.01"),("press","--full-force-n","0")] {
        #expect(throws:StudioError.self) { try Engine.run([command,source.path,key,value,"--out",output.path]) }
        #expect(!FileManager.default.fileExists(atPath:output.path))
    }
    _ = try Engine.run(["press",source.path,"--click-level","0.52","--full-force-n","3300","--out",press.path])
    _ = try Engine.run(["states",press.path,"--carrier-hz","54","--gap-fraction","0.18","--out",output.path])
    for url in [press, output] {
        let timeline = try HistoryTimeline(data: Data(contentsOf: url), tool: Studio.cli)
        #expect(!timeline.enrolled)
    }
    var edited = try Project.read(Data(contentsOf:output))
    #expect(edited.bench.press?.clickLevel == 0.52 && edited.bench.press?.calibrationForceN == 3300)
    #expect(edited.bench.states?.carrierHz == 54 && edited.bench.states?.gapFraction == 0.18)
    edited.bench.press?.clickLevel = 0.45
    edited.bench.press?.calibrationForceN = 3000
    edited.bench.states?.carrierHz = 48
    edited.bench.states?.gapFraction = 0.21
    #expect(try edited.encoded() == base)
}

@Test func pressAndStatesCopiesPreserveHistoryAndOnlyBranchOnChange() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Source.hapticrules")
    let unchanged = root.appendingPathComponent("Unchanged.hapticrules")
    let press = root.appendingPathComponent("Press.hapticrules")
    let pulse = root.appendingPathComponent("Pulse.hapticrules")
    let asset = root.appendingPathComponent("Guide.txt")
    try Data("guide".utf8).write(to: asset)
    let raw = try rules().encoded() + Data([10, 32])
    var history = try HistoryTimeline(data: raw, tool: Studio.cli)
    history.enable()
    let pin = try HistoryReference.make(file: asset, relativeTo: source, kind: "note", role: "guide")
    try history.link(pin)
    var future = rules()
    future.name = "Pending"
    try history.record(future.encoded(), op: "Rename")
    try history.undo()
    let original = try history.encoded()
    try original.write(to: source)

    _ = try Engine.run(["press", source.path, "--out", unchanged.path])
    #expect(try Data(contentsOf: unchanged) == original)
    _ = try Engine.run(["press", source.path, "--click-level", "0.52", "--out", press.path])
    let first = try HistoryTimeline(data: Data(contentsOf: press), tool: Studio.cli)
    #expect(first.steps.map(\.seq) == [1, 3] && first.redoName == nil)
    #expect(first.undoName == "Edit Material Press")
    let command = ["states", press.path, "--carrier-hz", "54", "--out", pulse.path]
    _ = try Engine.run(command)
    let saved = try Data(contentsOf: pulse)
    var copy = try HistoryTimeline(data: saved, tool: Studio.cli)
    try copy.verify()
    #expect(copy.enrolled && copy.projectId == history.projectId && copy.cursor == 3)
    #expect(copy.undoName == "Edit Continuous States" && copy.references == [pin])
    #expect(copy.references.first?.status(relativeTo: pulse) == "current")
    #expect(try copy.originalData() == raw)
    try copy.undo()
    #expect(copy.current == first.current)
    try copy.undo()
    #expect(copy.current == raw && copy.references == [pin])
    #expect(throws: (any Error).self) { try Engine.run(command) }
    #expect(throws: (any Error).self) { try Engine.run(["press", source.path, "--out", source.path]) }
    #expect(try Data(contentsOf: pulse) == saved)
    #expect(try Data(contentsOf: source) == original)
}

@Test func rulesEditsRespectHistoryBudgetAndSourceFreeStatesStayPlain() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Source.hapticrules")
    let output = root.appendingPathComponent("Pulse.hapticrules")
    let plain = try Project().encoded()
    var history = try HistoryTimeline(data: plain, tool: Studio.cli)
    history.enable()
    try history.setBudget(plain.count)
    let original = try history.encoded()
    try original.write(to: source)
    #expect(throws: HistoryError.self) {
        try Engine.run(["states", source.path, "--out", output.path])
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(try Data(contentsOf: source) == original)
    _ = try Engine.run(["states", "--out", output.path])
    let timeline = try HistoryTimeline(data: Data(contentsOf: output), tool: Studio.cli)
    #expect(!timeline.enrolled)
    #expect(try Project.read(timeline.current).bench.states != nil)
}

@Test func calibrationInvalidRuntimeClickDoesNotAdvanceHost() {
    var director = hc_director(), host = hc_press_host()
    hc_init(&director,789)
    let strengths = [UInt8](repeating:3,count:10)
    for bad in [Float.zero,-1,1.01,.nan,.infinity] {
        let flags = hc_press_dispatch_tuned(&host,&director,500,0.75,nil,strengths,3000,1400,1,50,bad,{ _,_,_ in 1 },nil)
        #expect(flags == -1 && host.attempts == 0 && host.state.last_update_ms == 0)
        #expect(host.clicks == 0 && host.fractures == 0)
    }
}
