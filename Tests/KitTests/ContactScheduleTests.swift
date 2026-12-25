import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func scheduledContacts(_ events: [Event], states: Bool = false) throws -> ContactSequence {
    var project = Project()
    if states { project.bench.states = StateMix() }
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: events))
    return try ContactSequence(project)
}

private func silentBurst(_ count: Int, duration: Double = 0.5) throws -> ContactSequence {
    let event = Event(kind: .detent, time: 3.995, duration: duration, gain: 0)
    return try scheduledContacts(Array(repeating: event, count: count), states: true)
}

@Test func planSharesTheCallbackRenderAndChecksIndependentTiming() throws {
    let events = (0..<35).map { i in
        Event(kind: .slide, time: 3.995, speedMps: 0.25, duration: 0.018,
              pan: i.isMultiple(of: 2) ? -0.8 : 0.8, stickSlip: i.isMultiple(of: 3))
    }
    let draft = try scheduledContacts(events, states: true)
    let source = try draft.review()
    for block in [1, 31, 127, 4096] {
        let (review, render, timing) = try TimingReview.checkedDraft(draft, blockFrames: block)
        let separate = try TimingReview(project: source.project, blockFrames: block)
        #expect(timing == separate)
        #expect(timing.matchesSingleFrame)
        #expect(timing.blockFrames == block && review.spans == source.spans)
        #expect(review.queuePeak == timing.queuePeak && review.drains == timing.intraFrameDrains)
        let reference = try Bake(source.project, blockFrames: 1)
        #expect(render.scope == reference.scope && render.samples == reference.samples)
    }
}

@Test func delayEditsReuseOnlyAnAlreadyCheckedTimeline() throws {
    // Three waves of 16 voices require 0, 10 and 20 ms. The first blocked
    // row changes when the middle group fits, even before a proposal is ready.
    let draft = try silentBurst(48, duration: 0.01)
    let ready = try ContactSchedule(draft, maximumDelayMS: 20, blockFrames: 7)
    #expect(ready.report.status == .ready)
    for ms in [0, 9, 10, 19, 20, 60_000] {
        let reused = try #require(ready.adjusting(maximumDelayMS: ms, blockFrames: 7))
        let fresh = try ContactSchedule(draft, maximumDelayMS: ms, blockFrames: 7)
        #expect(reused.report == fresh.report)
        #expect(reused.proposal?.items == fresh.proposal?.items)
        if ms < 20 {
            #expect(reused.report.firstBlockedIndex == (ms < 10 ? 16 : 32))
            #expect(reused.report.after == nil && reused.report.difference == nil && reused.proposal == nil)
        }
    }
    let blocked = try ContactSchedule(draft, maximumDelayMS: 0, blockFrames: 7)
    #expect(blocked.adjusting(maximumDelayMS: 10, blockFrames: 7)?.report.firstBlockedIndex == 32)
    #expect(blocked.adjusting(maximumDelayMS: 20, blockFrames: 7) == nil)
    #expect(ready.adjusting(maximumDelayMS: 20, blockFrames: 32) == nil)
    #expect(ready.adjusting(maximumDelayMS: Int.max, blockFrames: 7) == nil)
    #expect(ready.adjusting(maximumDelayMS: -1, blockFrames: 7) == nil)
    #expect(ready.proposal != nil && ready.report.after != nil)
}

@Test func planKeepsFixedReleasesAndRequiresTheFullOnsetBudget() throws {
    let draft = try silentBurst(32)
    let original = try draft.review()
    let blocked = try ContactSchedule(draft, maximumDelayMS: 499)
    #expect(blocked.proposal == nil)
    #expect(blocked.report.status == .delayLimit)
    #expect(blocked.report.allowedDelayFrames == 1_497)
    #expect(blocked.report.firstBlockedIndex == 16)
    #expect(blocked.report.requiredDelayFrames == 1_500)
    #expect(blocked.report.requiredMilliseconds == 500)
    #expect(blocked.report.after == nil)
    #expect(blocked.report.summary.contains("fixed state releases at frame 11985"))
    #expect(blocked.report.releaseCrossings == 16)
    #expect(draft.items.allSatisfy { $0.event.time == 3.995 })

    let schedule = try ContactSchedule(draft, maximumDelayMS: 500)
    let report = schedule.report
    #expect(report.status == .ready)
    #expect(report.moves.map(\.index) == Array(16..<32))
    #expect(report.moves.allSatisfy {
        $0.originalFrame == 11_985 && $0.startFrame == 13_485 && $0.durationFrames == 1_500 &&
        $0.delayFrames == 1_500 && $0.delayMilliseconds == 500 && $0.crossedReleaseFrame == 11_985
    })
    #expect(report.fixedStates.map(\.frame) == [0, 11_985])
    #expect(report.fixedStates.map(\.updates) == [3, 3])
    #expect(report.fixedStates.map(\.afterContacts) == [false, true])
    #expect(report.before.voiceSteals == 16 && report.before.extraDrains == 1)
    #expect(report.before.preloadedRejections == 3)
    let after = try #require(report.after)
    #expect(after.frames == 14_985)
    #expect(after.queuePeak == 19 && after.voiceSteals == 0 && after.extraDrains == 0)
    #expect(after.preloadedRejections == 0 && after.earlyUpdates == 35)

    let proposed = try #require(schedule.proposal)
    let final = try proposed.review()
    #expect(final.fixedStateFrames == original.fixedStateFrames)
    #expect(final.project.bench == original.project.bench)
    let source = try Bake(original.project), shifted = try Bake(final.project)
    // hc_fire and the final quantizer share a seeded random sequence.
    // The silent contacts leave the scope unchanged but can change the
    // final dither while the three states release.
    let difference = try #require(report.difference)
    #expect(difference.changedScopeFrames == 0)
    let changed = zip(source.samples,shifted.samples).enumerated().filter { $0.element.0 != $0.element.1 }
    #expect(difference.firstChangedFrame == changed.first.map { $0.offset / 2 })
    #expect(difference.changedDriveValues == changed.count && difference.maximumDriveDelta <= 2)
    #expect(source.scope == Array(shifted.scope.prefix(source.scope.count)))
    #expect(source.samples.prefix(23_970) == shifted.samples.prefix(23_970))
    #expect(shifted.samples.dropFirst(24_000).allSatisfy { $0 == 0 })
    #expect(shifted.scope.dropFirst(24_000).allSatisfy { $0 == 0 })
    for block in [1, 31, 32, 127, 480, 4096] {
        let check = try Bake(final.project, blockFrames: block)
        #expect(check.samples == shifted.samples && check.scope == shifted.scope)
        #expect(check.queueFlushes == 0 && check.stolen == 0)
    }
    let repeated = try ContactSchedule(proposed, maximumDelayMS: 0)
    #expect(repeated.report.status == .unchanged)
    #expect(repeated.report.before == repeated.report.after)
    #expect(repeated.report.moves.isEmpty)
}

@Test func planResolvesTheRemainingStealsAfterOneFrameStaggering() throws {
    var draft = try silentBurst(32)
    let initial = try draft.review()
    let changed = draft.stagger(draft.items[0].id, using: initial)
    #expect(changed)
    let blocked = try ContactSchedule(draft, maximumDelayMS: 494)
    #expect(blocked.report.status == .delayLimit)
    #expect(blocked.report.requiredDelayFrames == 1_484)
    #expect(blocked.report.before.queuePeak == 4 && blocked.report.before.voiceSteals == 16)
    let fixed = try ContactSchedule(draft, maximumDelayMS: 495)
    #expect(fixed.report.releaseCrossings == 0)
    #expect(fixed.report.after?.voiceSteals == 0 && fixed.report.after?.extraDrains == 0)
    #expect(fixed.report.after?.preloadedRejections == 0)
    #expect(fixed.report.moves.map(\.originalFrame) == Array(12_001...12_016))
    #expect(fixed.report.moves.map(\.startFrame) == Array(13_485...13_500))
    #expect(fixed.report.moves.allSatisfy { $0.delayFrames == 1_484 })
    #expect(fixed.report.summary.contains("12001 → 13485 (1484 frames, 494.667 ms)"))
    let final = try #require(fixed.proposal)
    #expect(Array(final.items.prefix(16)) == Array(draft.items.prefix(16)))
    #expect(try final.review().fixedStateFrames == initial.fixedStateFrames)
}

@Test func callbackCapacityCanDelayContactsWithIdleVoices() throws {
    let events = (0..<40).map { i in
        Event(kind: .detent, time: Double(i * 20) / 3000, duration: 0.005)
    }
    let draft = try scheduledContacts(events)
    let short = try ContactSchedule(draft, maximumDelayMS: 127, blockFrames: 1024)
    #expect(short.report.firstBlockedIndex == 32)
    #expect(short.report.before.voiceSteals == 0 && short.report.before.preloadedRejections == 8)
    #expect(short.report.requiredDelayFrames == 384)
    let fit = try ContactSchedule(draft, maximumDelayMS: 128, blockFrames: 1024)
    #expect(fit.report.moves.count == 8)
    #expect(fit.report.moves.first?.reason == .callbackLimit)
    #expect(fit.report.moves.allSatisfy { $0.startFrame == 1_024 })
    #expect(fit.report.after?.preloadedPeak == 32)
    #expect(fit.report.after?.preloadedRejections == 0)
    let narrow = try ContactSchedule(draft, maximumDelayMS: 0, blockFrames: 32)
    #expect(narrow.report.status == .unchanged)
    #expect(narrow.adjusting(maximumDelayMS: 100, blockFrames: 32)?.report.status == .unchanged)
    #expect(try narrow.proposal?.review().project.input == draft.review().project.input)

    let reserved = try ContactSchedule(scheduledContacts(events, states: true), maximumDelayMS: 148, blockFrames: 1024)
    #expect(reserved.report.moves.first?.index == 29)
    #expect(reserved.report.moves.first?.delayFrames == 444)
    #expect(reserved.report.after?.preloadedPeak == 32)
}

@Test func originalAndPlaybackOrderSurviveAReversedSourceTie() throws {
    // Row zero originally plays after the 17 simultaneous contacts. A
    // collapsed tie would make it play before row 17. Keep one extra frame.
    var events = [Event(kind: .slide, time: 1.0 / 3000, duration: 0.0051, tag: "last", stickSlip: true)]
    for i in 1...17 {
        events.append(Event(kind: .detent, time: 0, duration: 0.0051, tag: String(i)))
    }
    let draft = try scheduledContacts(events)
    let result = try ContactSchedule(draft, maximumDelayMS: 5)
    #expect(result.report.moves.map(\.index) == [17, 0])
    #expect(result.report.moves.map(\.startFrame) == [15, 16])
    #expect(result.report.moves.map(\.reason) == [.voiceLimit, .preserveOrder])
    #expect(result.report.moves.map(\.durationFrames) == [15, 15])
    let edited = try #require(result.proposal)
    #expect(edited.items.map(\.id) == draft.items.map(\.id))
    #expect(edited.items.map(\.event.tag) == draft.items.map(\.event.tag))
    #expect(edited.items[0].event.stickSlip == true)
    let baked = try Bake(edited.review().project)
    #expect(baked.recipes.last?.kind == .slide)
    #expect(baked.stolen == 0)
}

@Test func schedulingPreservesContactParametersAndUnknownFields() throws {
    var rows = [[String: Any]]()
    for i in 0..<30 {
        let kind = Contact.allCases[i % Contact.allCases.count]
        let event: [String: Any] = [
            "kind": kind.rawValue, "time": 0.018, "duration": 0.135, "gain": 0.85,
            "pan": Double((i % 11) - 5) / 5, "speedMps": 1.2, "stickSlip": kind == .slide,
            "materialB": "rubber", "tag": "tag-\(i)", "gameContactID": 500+i
        ]
        rows.append(event)
    }
    var project = Project()
    project.input = try JSONSerialization.data(withJSONObject: [
        "schemaVersion":1, "events":rows, "scene":"sample", "busGains":["slide":0.6]
    ])
    let draft = try ContactSequence(project)
    let result = try ContactSchedule(draft, maximumDelayMS: 135)
    let proposed = try #require(result.proposal)
    let edited = try proposed.review().project
    let a = try Bake(project), b = try Bake(edited)
    #expect(a.gains == b.gains && a.recipes.count == b.recipes.count)
    for (old,new) in zip(a.events,b.events) {
        let left = old.event.contact, right = new.event.contact
        #expect(left.kind == right.kind && left.duration == right.duration)
        #expect(left.frequency == right.frequency && left.pan == right.pan)
        #expect(left.grains == right.grains && left.decay == right.decay && left.level == right.level)
    }
    let bytes = try #require(edited.input)
    let decoded = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(decoded["scene"] as? String == "sample")
    let records = try #require(decoded["events"] as? [[String: Any]])
    #expect(records.compactMap { $0["gameContactID"] as? Int } == Array(500..<530))
    #expect(proposed.items.map(\.event.stickSlip) == draft.items.map(\.event.stickSlip))
    #expect(result.report.before.driveSHA256 != result.report.after?.driveSHA256)
    #expect((result.report.difference?.changedScopeFrames ?? 0) > 0)
    #expect(result.report.after?.voiceSteals == 0)
}

@Test func planChecksTimelineAndMaximumInputWithoutDroppingTail() throws {
    let tooLate = try scheduledContacts(Array(repeating: Event(kind: .roll, time: 59, duration: 1), count: 17))
    let rejected = try ContactSchedule(tooLate, maximumDelayMS: 60_000)
    #expect(rejected.report.status == .timelineLimit)
    #expect(rejected.report.firstBlockedIndex == 16)
    #expect(rejected.report.requiredDelayFrames == 3_000)
    #expect(rejected.proposal == nil)
    let lower = try #require(rejected.adjusting(maximumDelayMS: 0, blockFrames: 32))
    #expect(lower.report.status == .timelineLimit && lower.report.firstBlockedIndex == 16)
    #expect(lower.proposal == nil && lower.report.after == nil && lower.report.difference == nil)

    let saturated = try scheduledContacts(Array(repeating: Event(kind: .detent, time: 0, duration: 0.005), count: 4096))
    let full = try ContactSchedule(saturated, maximumDelayMS: 1_275, blockFrames: 1)
    #expect(full.report.requiredDelayFrames == 3_825)
    #expect(full.report.moves.count == 4_080)
    #expect(full.report.after?.frames == 3_840)
    #expect(full.report.after?.voiceSteals == 0)
    #expect(full.report.after?.preloadedRejections == 0)
    #expect(full.proposal?.items.count == 4_096)
    #expect(throws: StudioError.self) { try ContactSchedule(saturated, maximumDelayMS: -1) }
    #expect(throws: StudioError.self) { try ContactSchedule(saturated, maximumDelayMS: 60_001) }
    #expect(throws: StudioError.self) { try ContactSchedule(saturated, maximumDelayMS: 100, blockFrames: 0) }
}

@Test func planCommandIsReadOnlyUntilAFeasibleNewCopyIsRequested() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appendingPathComponent("Original.hapticrules")
    let output = dir.appendingPathComponent("Proposed.hapticrules")
    let overflow = dir.appendingPathComponent("Late.hapticrules")
    let data = try silentBurst(32).review().project.encoded()
    try data.write(to:input)
    let late = try scheduledContacts(Array(repeating:Event(kind:.roll,time:59,duration:1),count:17))
    try late.review().project.encoded().write(to: overflow)
    let command = ["events","plan",input.path]
    let args = ["--max-delay-ms","500","--block-frames","32"]
    let out = ["--out",output.path]
    let json = try Engine.run(command + args + ["--json"])
    let parsed = try JSONDecoder().decode(ContactSchedule.Report.self, from: Data(json.utf8))
    #expect(parsed.status == .ready && parsed.releaseCrossings == 16)
    #expect(parsed.requiredMilliseconds == 500)
    #expect(!json.contains(dir.path))
    #expect(try Engine.run(command + ["--max-delay-ms","499"]).contains("Delay limit exceeded"))
    for bad in [[], ["--json"], ["--max-delay-ms","499"], ["--max-delay-ms","infinity"],
                args + ["--json","--json"], args + ["--block-frames","33"], args + ["--max-delay-ms","100"]] {
        #expect(throws: (any Error).self) { try Engine.run(command + bad + out) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
    #expect(throws: StudioError.self) {
        try Engine.run(["events","plan",overflow.path,"--max-delay-ms","60000"] + out)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(try Engine.run(command + args + out + ["--json"]) == json)
    let published = try Data(contentsOf: output)
    let preview = try ContactSchedule(ContactSequence(Project.read(data)), maximumDelayMS: 500)
    let checked = try #require(preview.proposal)
    #expect(try Project.read(published) == checked.review().project)
    #expect(throws: (any Error).self) { try Engine.run(command + args + out) }
    #expect(throws: (any Error).self) { try Engine.run(command + args + ["--out",input.path]) }
    #expect(try Data(contentsOf: output) == published)
    #expect(try Data(contentsOf: input) == data)
    #expect(try TimingReview(project: Project.read(published)).voiceSteals == 0)
}

@Test func planOnlyChangesTheActiveSequenceAndHonorsProjectHistory() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appendingPathComponent("Original.hapticrules")
    let output = dir.appendingPathComponent("Plan.hapticrules")
    let command = ["events", "plan", input.path, "--max-delay-ms", "500"]
    let publish = command + ["--out", output.path]
    var hidden = try silentBurst(32).review().project
    hidden.bench.singleEvent = true
    try hidden.encoded().write(to: input)
    #expect(throws: StudioError.self) { try Engine.run(command) }
    #expect(throws: StudioError.self) { try Engine.run(publish) }
    #expect(!FileManager.default.fileExists(atPath: output.path))

    let unchanged = try Project().encoded()
    try unchanged.write(to: input)
    #expect(try Engine.run(publish).contains("No timing changes needed"))
    #expect(try Data(contentsOf: output) == unchanged)

    let burst = try silentBurst(32).review().project.encoded()
    var source = try HistoryTimeline(data: unchanged, tool: Studio.cli)
    source.enable()
    try source.record(burst, op: "Import Contacts")
    let original = try source.encoded()
    try original.write(to: input)
    let copy = dir.appendingPathComponent("Revised.hapticrules")
    _ = try Engine.run(command + ["--out", copy.path])
    var history = try HistoryTimeline(data: Data(contentsOf: copy), tool: Studio.cli)
    try history.verify()
    #expect(history.projectId == source.projectId)
    #expect(history.steps.count == 2 && history.cursor == 2)
    #expect(try TimingReview(project: Project.read(history.current)).voiceSteals == 0)
    try history.undo()
    #expect(history.current == burst)
    try history.undo()
    #expect(history.current == unchanged)
    #expect(try Data(contentsOf: input) == original)
}
