import Foundation
import Testing
@testable import StudioKit

private let sequenceFixture = Data(#"""
{
  "schemaVersion": 1,
  "game": { "scene": "quarry", "seed": 392018 },
  "materials": { "sample": { "stiffness": 0.5, "loss": 0.5, "grainMM": 2, "layer": "custom" } },
  "busGains": { "slide": 0.75 },
  "events": [
    { "kind": "slide", "time": 0.5, "duration": 0.4, "materialB": "sample", "tag": "gravel",
      "stickSlip": true, "host": { "point": [9, 2, -3] } },
    { "kind": "detent", "time": 0, "duration": 0.01, "pan": -0.6 }
  ]
}
"""#.utf8)

private func corkProject() throws -> Project {
    let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
    var project = Project()
    project.inputName = "ContactBench.json"
    project.input = try Data(contentsOf: examples.appendingPathComponent("ContactBench.json"))
    return project
}

@Test func ruleMaterialsTargetOnlyTheEmbeddedCorkImpactAfterReopen() throws {
    var project = try corkProject()
    let original = try Bake(project).recipes
    let index = RuleMaterials.EventIndex(project.input)
    let materials = RuleMaterials(project, events: index)
    let sequence = try ContactSequence(project)
    #expect(materials.ids.sorted() == sequence.materialIDs)
    let cork = try #require(materials.ids.first { $0 == "cork" })
    #expect(materials[cork] == .event("cork"))
    #expect(materials[nil] == .any)
    var rule = ContactRule(id: "mute-cork", kind: "impact", material: cork)
    rule.gain = 0
    project.bench.rules.insert(rule, at: 0)

    let reopened = try Project.read(project.encoded())
    #expect(reopened.input == project.input)
    #expect(reopened.bench.materials == SurfacePreset.stock)
    let restored = RuleMaterials(reopened, events: .init(reopened.input))
    #expect(restored[reopened.bench.rules.first?.material] == .event("cork"))
    let changed = try Bake(reopened).recipes
    try #require(changed.count == original.count && changed.count == 6)
    #expect(original[0].level > 0 && original[1].level > 0)
    #expect(changed[1].start == 600 && changed[1].level == 0)
    for i in changed.indices where i != 1 {
        #expect(changed[i].level == original[i].level)
    }
    if let path = ProcessInfo.processInfo.environment["HAPTIC_RULE_REPLAY"] {
        try reopened.encoded().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }
}

@Test func ruleMaterialsSwitchByContentAndKeepMissingConditionsDistinctFromAny() throws {
    var project = try corkProject()
    let original = project.input
    let oldIndex = RuleMaterials.EventIndex(original)
    let rule = ContactRule(id: "cork-only", kind: "impact", material: "cork")
    project.bench.rules.append(rule)
    project.input = sequenceFixture // Same file name, different material library.
    let pending = RuleMaterials(project, events: oldIndex)
    #expect(!pending.ids.contains("cork"))
    #expect(pending[rule.material] == .unavailable("cork"))
    let newIndex = RuleMaterials.EventIndex(project.input)
    let reopened = try Project.read(project.encoded())
    let current = RuleMaterials(reopened, events: newIndex)
    #expect(current["sample"] == .event("sample"))
    #expect(current[reopened.bench.rules.last?.material] == .unavailable("cork"))
    #expect(current[nil] == .any)
    project.input = original
    #expect(RuleMaterials(project, events: oldIndex)[rule.material] == .event("cork"))

    // Preset changes must take effect without refreshing the event index.
    let named = SurfacePreset(id: "cork", name: "Studio cork")
    project.bench.materials.append(named)
    project.bench.materials.removeAll { $0.id == "stone" }
    let updated = RuleMaterials(project, events: oldIndex)
    #expect(updated.ids.filter { $0 == "cork" }.count == 1)
    #expect(updated["cork"] == .preset(named))
    let fallback = try #require(SurfacePreset.stock.first { $0.id == "stone" })
    #expect(updated["stone"] == .preset(fallback))
    #expect(updated.ids.count == Set(updated.ids).count)
}

@Test func sequenceEditsPreserveHostFieldsAndSourceIdentity() throws {
    var project = Project()
    project.bench.singleEvent = true
    project.bench.eventTag = "old single"
    project.input = sequenceFixture
    project.inputName = "Road.json"
    var sequence = try ContactSequence(project)
    let first = sequence.items[0].id, second = sequence.items[1].id
    #expect(!sequence.hasChanges)
    #expect(sequence.materialIDs.contains("sample") && sequence.materialIDs.contains("steel"))
    let initial = try sequence.review()
    #expect(initial.project.input == sequenceFixture)
    #expect(initial.project.inputName == "Road.json")
    #expect(!initial.project.bench.singleEvent && project.bench.singleEvent)
    #expect(initial.project.bench.eventTag == "old single")
    #expect(initial.spans[first]?.startFrame == 1_500)
    #expect(initial.spans[first]?.frames == 1_200)
    #expect(initial.spans[second]?.frames == 30)
    #expect(initial.spans[second]?.startFrame == 0)

    let copyID = sequence.duplicate(first)
    let duplicate = try #require(copyID)
    #expect(duplicate != first)
    var edit = sequence.items[1].event
    edit.kind = .impact
    edit.tag = nil
    edit.gain = 0.9
    edit.pan = 0.7
    sequence.update(duplicate, event: edit)
    sequence.moveStart(duplicate, toFrame: 0, length: 1_200)
    sequence.reorder(duplicate, offset: -1)
    sequence.reorder(duplicate, offset: -1)
    #expect(sequence.hasChanges)
    #expect(sequence.items.map(\.id) == [duplicate, first, second])
    let reviewed = try sequence.review()
    let bytes = try #require(reviewed.project.input)
    let root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    let rows = try #require(root["events"] as? [[String: Any]])
    #expect((root["game"] as? [String: Any])?["scene"] as? String == "quarry")
    #expect((root["busGains"] as? [String: Double])?["slide"] == 0.75)
    let materials = try #require(root["materials"] as? [String: [String: Any]])
    #expect(materials["sample"]?["layer"] as? String == "custom")
    for index in [0, 1] {
        #expect((rows[index]["host"] as? [String: [Int]])?["point"] == [9, 2, -3])
    }
    #expect(rows[0]["kind"] as? String == "impact")
    #expect(rows[0]["stickSlip"] == nil && rows[0]["tag"] == nil)
    #expect(rows[1]["stickSlip"] as? Bool == true)
    #expect(rows[1]["tag"] as? String == "gravel")
    let bake = try Bake(reviewed.project)
    #expect(bake.recipes.map(\.kind) == [.impact, .detent, .slide])
    #expect(reviewed.spans[duplicate]?.frames == 1_200)
    #expect(reviewed.spans[second]?.frames == 30)
    sequence.reorder(duplicate, offset: 1)
    sequence.reorder(duplicate, offset: 1)
    let reordered = try sequence.review()
    #expect(try Bake(reordered.project).recipes.map(\.kind) == [.detent, .impact, .slide])
    #expect(sequence.remove(duplicate) == second)
    #expect(!sequence.hasChanges)
    #expect(try sequence.review().project.input == sequenceFixture)
    #expect(sequence.remove(first) == second)
    #expect(sequence.remove(second) == nil)
    #expect(sequence.items.count == 1)
}

@Test func sequenceInsertionAndDraggingRespectFrameAndDurationLimits() throws {
    var project = Project()
    project["damping"] = 0.25
    var sequence = try ContactSequence(project)
    #expect(sequence.items.count == 6)
    #expect(try Bake(sequence.review().project).samples == Bake(project).samples)
    for kind in Contact.allCases {
        let added = sequence.add(kind, at: Int.max)
        let new = try #require(added)
        let review = try sequence.review()
        let span = try #require(review.spans[new])
        #expect((179_999...180_000).contains(span.endFrame))
        sequence.moveStart(new, toFrame: Int.min, length: span.frames, duration: span.duration)
        #expect(try sequence.review().spans[new]?.startFrame == 0)
        sequence.moveStart(new, toFrame: 1_501, length: span.frames, duration: span.duration)
        #expect(try sequence.review().spans[new]?.startFrame == 1_501)
        sequence.moveStart(new, toFrame: Int.max, length: span.frames, duration: span.duration)
        #expect(try sequence.review().spans[new]?.startFrame == span.startFrame)
        sequence.remove(new)
    }
    let row = sequence.items[0]
    var edited = row.event
    edited.duration = 0.0051
    sequence.update(row.id, event: edited)
    sequence.moveStart(row.id, toFrame: 180_000, length: 15)
    #expect(try sequence.review().spans[row.id]?.startFrame == 179_984)
    sequence.moveStart(row.id, toFrame: 0, length: Int.min)
    #expect(try sequence.review().spans[row.id]?.startFrame == 179_984)
}

@Test func exactStartFrameNudgeMovesOneStereoFrameAndRetainsHostFields() throws {
    var project = Project()
    project.input = sequenceFixture
    var sequence = try ContactSequence(project)
    let slide = sequence.items[0], detent = sequence.items[1]
    let original = try Bake(project)
    let moved = sequence.setStartFrame(1_501, for: slide.id)
    #expect(moved && sequence.items[1] == detent)
    let review = try sequence.review()
    #expect(review.spans[slide.id]?.startFrame == 1_501 && review.spans[slide.id]?.frames == 1_200)
    let reopened = try Project.read(review.project.encoded())
    let edited = try Bake(reopened, blockFrames: 127)
    // The detent has finished. One frame of silence before the slide must
    // shift its complete stereo drive without changing the signal.
    var expected = original.samples
    expected.insert(contentsOf: [0, 0], at: 2 * 1_500)
    #expect(edited.samples == expected && edited.recipes.map(\.start) == [0, 1_501])
    let bytes = try #require(reopened.input)
    let root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    let rows = try #require(root["events"] as? [[String: Any]])
    #expect((rows[0]["host"] as? [String: [Int]])?["point"] == [9, 2, -3])
    #expect(try TimingReview(project: reopened, blockFrames: 32).matchesSingleFrame)
}

@Test func exactStartFramePreservesFractionalTimesAndRepairsInvalidTails() throws {
    // 179718.75 + 281.25 rounds independently to 179719 + 281.
    // Typing that exact start as a whole frame would exceed 60 seconds.
    let event = Event(kind: .slide, time: 59.90625, duration: 0.09375)
    var project = Project()
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [event]))
    var sequence = try ContactSequence(project)
    let id = sequence.items[0].id
    let span = try #require(sequence.items[0].span)
    #expect(span.startFrame == 179_719 && span.latestStartFrame == 179_718)
    let same = sequence.setStartFrame(span.startFrame, for: id)
    let later = sequence.setStartFrame(.max, for: id)
    #expect(!same && !later && !sequence.hasChanges)
    #expect(try sequence.review().project.input == project.input)

    // Use the latest draft duration before waiting for another review.
    var edit = event
    edit.time = 59.9375
    edit.duration = 0.0625
    sequence.update(id, event: edit)
    sequence.setStartFrame(.max, for: id)
    #expect(sequence.items[0].span?.startFrame == 179_812)
    #expect(try sequence.review().frames == 180_000)
    edit.time = 59.99001
    edit.duration = 0.01
    sequence.update(id, event: edit)
    let fixed = sequence.setStartFrame(179_970, for: id)
    #expect(fixed && sequence.items[0].event.time == 59.99)
    #expect(try sequence.review().frames == 180_000)
    sequence.setStartFrame(.min, for: id)
    #expect(sequence.items[0].event.time == 0)
    let missing = sequence.setStartFrame(2, for: UUID())
    #expect(!missing && sequence.items[0].event.time == 0)
}

@Test func contactEndRespectsBothAuthoredAndRenderedSixtySecondLimits() throws {
    // Both values are exact in binary. Their sum is 60 s, but rounding each
    // half frame independently gives 179,813 + 188 = 180,001 frames.
    let contact = Event(kind: .slide, time: 59.9375, duration: 0.0625)
    var project = Project()
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [contact]))
    var sequence = try ContactSequence(project)
    let row = sequence.items[0]
    let span = try #require(row.span)
    #expect(span.endFrame == 180_001)
    #expect(throws: StudioError.self) { try sequence.review() }
    #expect(throws: StudioError.self) { try Engine.Session(project) }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rules = folder.appendingPathComponent("End.hapticrules")
    let drive = folder.appendingPathComponent("End.s8")
    let saved = Data([1,2,3,4])
    try project.encoded().write(to: rules)
    try saved.write(to: drive)
    let render = ["render",rules.path,"--out",drive.path]
    #expect(throws: StudioError.self) { try Engine.run(render) }
    #expect(try Data(contentsOf: drive) == saved)

    sequence.moveStart(row.id, toFrame: Int.max, length: span.frames)
    let repaired = try sequence.review()
    #expect(repaired.spans[row.id]?.startFrame == 179_812)
    #expect(repaired.frames == 180_000)
    try repaired.project.encoded().write(to: rules)
    _ = try Engine.run(render)
    #expect(try Data(contentsOf: drive).count == 360_000)

    // 0.168 * 3000 is just above 504 in Double. Dragging must still reach
    // the same final frame as a typed 59.832-second start.
    var decimal = contact
    decimal.duration = 0.168
    sequence.update(row.id, event: decimal)
    sequence.moveStart(row.id, toFrame: Int.max, length: 504)
    #expect(sequence.items[0].event.time == 59.832)
    #expect(try sequence.review().frames == 180_000)
}

@Test func sequenceRapidAddUsesTheCurrentDraftBeforeAnotherReview() throws {
    var project = Project()
    project.bench.singleEvent = true
    project.input = sequenceFixture
    var sequence = try ContactSequence(project)
    let initial = try sequence.review()
    let id = sequence.items[0].id
    let copy = sequence.duplicate(id)
    let duplicate = try #require(copy)
    #expect(initial.spans[duplicate] == nil)
    var event = sequence.items[1].event
    event.time = 1.5002
    event.duration = 0.0051
    sequence.update(duplicate, event: event)
    // No render between these edits. The 3 kHz director rounds the new
    // contact to 4,501 and uses 15 frames, even with sub-frame input.
    let added = sequence.add(.detent, after: duplicate)
    let detent = try #require(added)
    let next = sequence.add(.roll, after: detent)
    let roll = try #require(next)
    let review = try sequence.review()
    #expect(review.spans[duplicate]?.startFrame == 4_501)
    #expect(review.spans[detent]?.startFrame == 4_516)
    #expect(review.spans[roll]?.startFrame == 4_606)
    #expect(review.frames == 5_956)
    for item in sequence.items { #expect(item.span == review.spans[item.id]) }
    let reopened = try Project.read(review.project.encoded())
    let baked = try Bake(reopened)
    #expect(baked.recipes.map(\.start) == [0,1_500,4_501,4_516,4_606])
    #expect(try Engine.Session(reopened).duration == Double(review.frames)/3_000)
    #expect(try TimingReview(project: reopened, blockFrames: 127).matchesSingleFrame)
    let wav = Engine.actuatorClip(baked)
    try #require(wav.count == 44 + 4 * review.frames)
    #expect(stride(from:45,to:wav.count,by:2).map { Int8(bitPattern:wav[$0]) } == baked.samples)
    if let path = ProcessInfo.processInfo.environment["HAPTIC_CONTACT_REPLAY"] {
        try reopened.encoded().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }
}

@Test func sequenceDraftRecomputesTaggedLengthsAndRejectsUnintendedOverlap() throws {
    var project = Project()
    project.input = sequenceFixture
    var rule = ContactRule(id: "tagged", kind: "impact", material: "sample", tag: "gravel")
    rule.damping = 0.5
    project.bench.rules.append(rule)
    var sequence = try ContactSequence(project)
    let first = sequence.items[0]
    let previous = try #require(try sequence.review().spans[first.id])
    var edited = first.event
    edited.kind = .impact
    edited.duration = nil
    sequence.update(first.id, event: edited)
    let span = try #require(sequence.items[0].span)
    #expect(previous.frames == 1_200 && span.frames == 1_065)
    let added = sequence.add(.detent, after: first.id)
    let id = try #require(added)
    #expect(sequence.items.last?.span?.startFrame == 2_565)
    // A gesture that began with the previous review cannot clamp to its old length.
    sequence.moveStart(first.id, toFrame: Int.max, length: previous.frames, duration: previous.duration)
    let last = try #require(sequence.items[0].span)
    #expect(last.startFrame == span.latestStartFrame)
    #expect((179_999...180_000).contains(last.endFrame))
    let snapshot = sequence.items
    let rejected = sequence.add(.slide, after: first.id)
    #expect(rejected == nil && sequence.items == snapshot)
    let checked = try sequence.review()
    #expect(checked.spans[id]?.startFrame == 2_565)
    #expect(checked.spans[first.id] == last)
    edited.duration = 0.004
    sequence.update(first.id, event: edited)
    let invalid = sequence.add(.roll, after: first.id)
    #expect(invalid == nil && sequence.items[0].span == nil)
}

@Test func indexedRecipesKeepMaximumSequenceEqualToExplicitGainEvents() throws {
    // Repeated tagged bursts exercise stable source order, auto durations,
    // fallback to wood and first-match ties above the runtime voice limit.
    let count = 128
    var presets = [ContactRule]()
    var wood = ContactRule(id: "wood", kind: "impact", material: "wood")
    wood.gain = 0
    presets.append(wood)
    for i in 0..<count {
        var rule = ContactRule(id: "first-\(i)", kind: "impact",
                               material: i.isMultiple(of: 2) ? "wood" : nil, tag: "contact-\(i)")
        rule.gain = Double(i + 1) / Double(count)
        presets.append(rule)
        var duplicate = ContactRule(id: "last-\(i)", kind: "impact", material: rule.material, tag: rule.tag)
        duplicate.gain = 0
        presets.append(duplicate)
    }
    var events = [Event](), explicit = [Event]()
    for i in 0..<ContactSequence.limit {
        let index = i % count
        var event = Event(kind: .impact, time: Double(i / count) * 0.125,
                          materialB: i.isMultiple(of: 3) ? nil : "wood", tag: "contact-\(index)")
        events.append(event)
        event.gain = Double(index + 1) / Double(count)
        explicit.append(event)
    }
    var authored = Project(), plain = Project()
    authored.bench.rules = presets
    authored.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: events))
    plain.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: explicit))
    let sequence = try ContactSequence(Project.read(authored.encoded()))
    let (review, result) = try sequence.checkedDraft()
    let reference = try Bake(plain)
    #expect(review.spans.count == ContactSequence.limit)
    #expect(sequence.items.allSatisfy { $0.span == review.spans[$0.id] })
    #expect(result.recipes.map(\.level) == reference.recipes.map(\.level))
    #expect(result.stolen == reference.stolen && result.stolen > 0)
    #expect(result.samples == reference.samples && result.scope == reference.scope)
    #expect(result.samples.contains { $0 != 0 })
}

@Test func sequenceMaximumBurstUsesRuntimeQueueAndStateRelease() throws {
    var project = Project()
    project.bench.states = StateMix()
    let event = Event(kind: .detent, time: 3.995, duration: 0.5, gain: 0)
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: Array(repeating: event, count: 4_096)))
    var sequence = try ContactSequence(project)
    #expect(sequence.add(.slide, at: 0) == nil)
    #expect(sequence.duplicate(sequence.items[0].id) == nil)
    let review = try sequence.review()
    #expect(review.spans.count == 4_096)
    #expect(review.queuePeak == 32)
    #expect(review.drains == 128)
    #expect(review.voiceSteals == 4_080)
    #expect(review.frames == 13_485)
    #expect(try Bake(review.project).samples.dropFirst(24_000).allSatisfy { $0 == 0 })
    let selected = sequence.items[3_999].id
    #expect(review.simultaneous(with: selected) == 4_096)
    let changed = sequence.stagger(selected, using: review)
    #expect(changed)
    let updated = try sequence.review()
    #expect(updated.simultaneous(with: selected) == 1)
    #expect(updated.queuePeak == 4 && updated.drains == 0)
    #expect(updated.voiceSteals > 0)
    #expect(Set(updated.spans.values.map(\.startFrame)).count == 4_096)
    #expect(try Bake(updated.project).samples.dropFirst(24_000).allSatisfy { $0 == 0 })
}

@Test func staggerUsesRoundedFrameTiesAndSkipsOccupiedStartsAtomically() throws {
    var project = Project()
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [
        Event(kind: .impact, time: 0.1001),
        Event(kind: .slide, time: 0.1),
        Event(kind: .detent, time: 301.0 / 3_000),
        Event(kind: .roll, time: 0.0999)
    ]))
    var sequence = try ContactSequence(project)
    let before = try sequence.review()
    let selected = sequence.items[3].id
    #expect(before.simultaneous(with: selected) == 3)
    let changed = sequence.stagger(selected, using: before)
    #expect(changed)
    let after = try sequence.review()
    #expect(sequence.items.compactMap { after.spans[$0.id]?.startFrame } == [300, 302, 301, 303])
    #expect(sequence.items[0].event.time == 0.1001)
    let stale = sequence.stagger(selected, using: before)
    #expect(!stale)
    let alone = sequence.stagger(selected, using: after)
    #expect(!alone)

    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [
        Event(kind: .impact, time: 59, duration: 0.01),
        Event(kind: .slide, time: 59, duration: 0.1),
        Event(kind: .roll, time: 59, duration: 1)
    ]))
    var full = try ContactSequence(project)
    let last = try full.review()
    let didMove = full.stagger(full.items[1].id, using: last)
    #expect(!didMove)
    #expect(!full.hasChanges)
    #expect(try full.review().project.input == project.input)
}

@Test func applyingManyContactEditsSurvivesReopenAsOneUndoStep() throws {
    var project = Project()
    project.input = sequenceFixture
    project.inputName = "Road.json"
    project.bench.singleEvent = true
    let before = try project.encoded()
    var history = try HistoryTimeline(data: before, tool: Studio.cli)
    history.enable()
    var draft = try ContactSequence(project)
    for kind in Contact.allCases {
        draft.add(kind, at: 333)
    }
    draft.reorder(draft.items[0].id, offset: 1)
    draft.remove(draft.items[0].id)
    let after = try draft.review().project.encoded()
    try history.record(after, op: "Edit Contact Sequence")
    var saved = try HistoryTimeline(data: history.encoded(), tool: Studio.cli)
    #expect(saved.steps.count == 1)
    #expect(saved.current == after)
    try saved.undo()
    #expect(saved.current == before)
    #expect(try Project.read(saved.current) == project)
    try saved.redo()
    #expect(saved.current == after)
    #expect(try ContactSequence(Project.read(saved.current)).items.count == 6)
}

@Test func invalidContactEditsBlockReviewUntilCorrected() throws {
    var sequence = try ContactSequence(Project())
    let row = sequence.items[0]
    for edited in [Event(kind: .roll, time: 0, duration: 0.0049),
                   Event(kind: .roll, time: 0, duration: 60.1),
                   Event(kind: .impact, time: -1),
                   Event(kind: .slide, time: 0, materialB: "absent"),
                   Event(kind: .slide, time: 0, pan: -1.1),
                   Event(kind: .fracture, time: 0, gain: 2.1),
                   Event(kind: .detent, time: 0, tag: " bad tag ")] {
        sequence.update(row.id, event: edited)
        #expect(throws: StudioError.self) { try sequence.review() }
    }
    sequence.update(row.id, event: row.event)
    #expect(!sequence.hasChanges)
    #expect(try sequence.review().spans.count == 6)
}

@Test func eventCopiesKeepPrivateHistoryOnlyOnRequest() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let output = root.appendingPathComponent("Copies")
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("Source.hapticrules")
    let events = root.appendingPathComponent("Burst.json")
    let burst = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [
        Event(kind: .impact, time: 0.1), Event(kind: .detent, time: 0.1)
    ]))
    try burst.write(to: events)
    var project = Project()
    project.bench.singleEvent = true
    var history = try HistoryTimeline(data: project.encoded(), tool: Studio.cli)
    history.enable()
    let pin = try HistoryReference.make(file: events, relativeTo: source, kind: "events", role: "input")
    try history.link(pin)
    let original = try history.encoded()
    try original.write(to: source)

    let imported = output.appendingPathComponent("Imported.hapticrules")
    let staggered = output.appendingPathComponent("Staggered.hapticrules")
    let edits = [
        (["events", "import", source.path, events.path], imported, "Import Contacts"),
        (["events", "stagger", imported.path, "--event", "1"], staggered, "Stagger Contacts")
    ]
    for (args, destination, label) in edits {
        let shared = output.appendingPathComponent("Shared-" + destination.lastPathComponent)
        _ = try Engine.run(args + ["--out", shared.path])
        let flat = try HistoryTimeline(data: Data(contentsOf: shared), tool: Studio.cli)
        #expect(!flat.enrolled && flat.references.isEmpty)
        let command = args + ["--out", destination.path, "--keep-history"]
        _ = try Engine.run(command)
        let saved = try Data(contentsOf: destination)
        var copy = try HistoryTimeline(data: saved, tool: Studio.cli)
        try copy.verify()
        #expect(copy.projectId == history.projectId && copy.references == [pin])
        #expect(copy.cursor == history.cursor + 1 && copy.undoName == label)
        #expect(copy.current == flat.current)
        let edited = try Project.read(copy.current)
        #expect(!edited.bench.singleEvent && edited.inputName == "Burst.json")
        let previous = history.current
        history = copy
        try copy.undo()
        #expect(copy.current == previous)
        #expect(throws: (any Error).self) { try Engine.run(command) }
        #expect(try Data(contentsOf: destination) == saved)
    }
    #expect(try Data(contentsOf: source) == original)
    #expect(try Data(contentsOf: events) == burst)
}

@Test func eventImportValidatesTheArchiveEvenWhenSharing() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("Source.hapticrules")
    let events = root.appendingPathComponent("Draft.json")
    let output = root.appendingPathComponent("Edited.hapticrules")
    try sequenceFixture.write(to: events)
    let plain = try Project().encoded()
    var history = try HistoryTimeline(data: plain, tool: Studio.cli)
    history.enable()
    var fields = try #require(JSONSerialization.jsonObject(with: history.encoded()) as? [String: Any])
    fields["name"] = "Conflicting edit"
    let damaged = try JSONSerialization.data(withJSONObject: fields)
    try damaged.write(to: source)
    let args = ["events", "import", source.path, events.path, "--out", output.path]
    for flags: [String] in [[], ["--keep-history"]] {
        #expect(throws: HistoryError.self) { try Engine.run(args + flags) }
        #expect(!fm.fileExists(atPath: output.path))
    }
    #expect(try Data(contentsOf: source) == damaged)
    try plain.write(to: source)
    #expect(throws: StudioError.self) { try Engine.run(args + ["--keep-history", "--keep-history"]) }
    _ = try Engine.run(["events", "import", source.path, events.path, "--keep-history", "--out", output.path])
    let edited = try HistoryTimeline(data: Data(contentsOf: output), tool: Studio.cli)
    #expect(!edited.enrolled && edited.references.isEmpty)
}

@Test func eventCommandsRoundTripWithoutOverwritingInputs() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let base = root.appendingPathComponent("Base.hapticrules"), output = root.appendingPathComponent("Edited.hapticrules")
    let input = root.appendingPathComponent("Draft.json"), copy = root.appendingPathComponent("Saved.json")
    let invalid = root.appendingPathComponent("Invalid.json"), rejected = root.appendingPathComponent("Rejected.hapticrules")
    var original = Project()
    original.bench.singleEvent = true
    original.bench.states = StateMix()
    let bytes = try original.encoded()
    try bytes.write(to: base)
    try sequenceFixture.write(to: input)
    try Data(#"{"schemaVersion":1,"events":[{"kind":"impact","time":0,"gain":-1}]}"#.utf8).write(to: invalid)
    let importArgs = ["events", "import", base.path, input.path, "--out", output.path]
    let exportArgs = ["events", "export", output.path, "--out", copy.path]
    #expect(try Engine.run(importArgs).contains("Imported 2 contacts"))
    #expect(try Engine.run(exportArgs) == "Exported 2 contacts.")
    let result = try Project.read(Data(contentsOf: output))
    #expect(result.input == sequenceFixture && result.inputName == "Draft.json")
    #expect(!result.bench.singleEvent)
    #expect(result.bench.states == original.bench.states)
    #expect(try Data(contentsOf: copy) == sequenceFixture)
    let current = try TimingReview(project: result, blockFrames: 128)
    original.bench.singleEvent = false
    original.input = sequenceFixture
    #expect(try TimingReview(project: original, blockFrames: 128).driveSHA256 == current.driveSHA256)
    for bad in [importArgs, exportArgs, ["events", "import", base.path, input.path, "--out", base.path],
                ["events", "export", output.path, "--out", input.path],
                ["events", "import", base.path, invalid.path, "--out", rejected.path],
                ["events", "export", output.path, "--out", rejected.path],
                ["events", "import"], ["events", "export", output.path, copy.path]] {
        #expect(throws: (any Error).self) { try Engine.run(bad) }
    }
    #expect(!files.fileExists(atPath: rejected.path))
    #expect(try Data(contentsOf: input) == sequenceFixture)
    #expect(try Data(contentsOf: base) == bytes)
    let burst = root.appendingPathComponent("Burst.hapticrules")
    var group = original
    group.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: [
        Event(kind: .impact, time: 0.1), Event(kind: .detent, time: 0.1)
    ]))
    try group.encoded().write(to: burst)
    let staggered = root.appendingPathComponent("Separated.hapticrules")
    let spread = ["events", "stagger", burst.path, "--event", "1", "--out", staggered.path]
    #expect(try Engine.run(spread).contains("Staggered 2 contacts."))
    let spaced = try ContactSequence(Project.read(Data(contentsOf: staggered)))
    #expect(spaced.items.map { Int(($0.event.time * 3_000).rounded()) } == [300, 301])
    for index in ["-1", "2", "no"] {
        #expect(throws: StudioError.self) {
            try Engine.run(["events","stagger",burst.path,"--event",index,"--out",rejected.path])
        }
    }
    #expect(!files.fileExists(atPath: rejected.path))
}
