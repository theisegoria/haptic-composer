import Foundation
import HapticRuntime
import Testing
@testable import StudioKit

private func timingProject(_ events: [Event], states: Bool = false) throws -> Project {
    var project = Project()
    if states { project.bench.states = StateMix() }
    project.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: events))
    return project
}

@Test(arguments: [29, 30, 31, 32, 33, 61, 62, 63, 64, 65, 4_096])
func releaseSurvivesFullQueues(_ count: Int) throws {
    let event = Event(kind: .detent, time: 3.995, duration: 0.5, gain: 0)
    let project = try timingProject(Array(repeating: event, count: count), states: true)
    let bake = try Bake(project, blockFrames: 127)
    #expect(bake.frames == 13_485)
    #expect(bake.samples.prefix(23_970).contains { $0 != 0 })
    #expect(bake.samples.dropFirst(24_000).allSatisfy { $0 == 0 })
    #expect(bake.scope.dropFirst(24_000).allSatisfy { $0 == 0 })
    #expect(bake.queuePeak == 32)
    #expect(bake.queueFlushes == (count + 2) / 32)
    #expect(bake.stolen == count - 16)
    let report = try TimingReview(project: project, blockFrames: 127)
    #expect(report.matchesSingleFrame)
    #expect(report.rejectedContacts == max(0, count - 32))
    #expect(report.rejectedStates == min(3, count - 29))
    #expect(report.overloadedBlocks == (count > 29 ? 1 : 0))
    #expect(report.busiest?.updates == count + 3)
}

@Test func callbackEdgesAndStableContactOrder() throws {
    let frames = [64, 31, 32, 0, 1, 63, 31]
    let project = try timingProject(frames.enumerated().map { index, frame in
        Event(kind: .detent, time: Double(frame) / 3_000, pan: Double(index) / 10)
    })
    let bake = try Bake(project)
    #expect(bake.events.map(\.frame) == [0, 1, 31, 31, 32, 63, 64])
    #expect(bake.events[2].event.contact.pan < bake.events[3].event.contact.pan)
    let report = try TimingReview(project: project)
    #expect(report.preloadedBlocks.map(\.startFrame) == [0, 32, 64])
    #expect(report.preloadedBlocks.map(\.updates) == [4, 2, 1])
    #expect(report.worstEarlyFrames == 31)
    #expect(report.earlyUpdates == 4)
    #expect(report.queuePeak == 2)
    #expect(report.rejected == 0)
    #expect(report.stateUpdates == 0)
    #expect(report.matchesSingleFrame)
    let narrow = try TimingReview(project: project, blockFrames: 1)
    #expect(narrow.earlyUpdates == 0 && narrow.worstEarlyFrames == 0)
    #expect(narrow.driveSHA256 == report.driveSHA256)
}

@Test func preloadedHostCanOverflowWithoutAnySimultaneousEvents() throws {
    let project = try timingProject((0..<35).map { i in
        Event(kind: .impact, time: Double(i) / 3_000)
    })
    let report = try TimingReview(project: project, blockFrames: 64)
    #expect(report.rejectedContacts == 3)
    #expect(report.rejectedStates == 0)
    #expect(report.earlyUpdates == 31 && report.worstEarlyFrames == 31)
    #expect(report.queuePeak == 1 && report.intraFrameDrains == 0)
    #expect(report.voiceSteals == 19 && report.matchesSingleFrame)
    let smaller = try TimingReview(project: project, blockFrames: 32)
    #expect(smaller.rejected == 0)
    #expect(smaller.driveSHA256 == report.driveSHA256)
}

@Test func timingCommandMatchesTheKitAndProtectsInputs() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
    let states = fixture.appendingPathComponent("States.hapticrules")
    let burst = fixture.appendingPathComponent("ReleaseBurst.json")
    var project = try Project.read(Data(contentsOf: states))
    project.input = try Data(contentsOf: burst)
    let report = try TimingReview(project: project, blockFrames: 480)
    let arguments = ["timing", states.path, "--events", burst.path, "--block-frames", "480"]
    let json = try Engine.run(arguments + ["--json"])
    #expect(try report.json() == json)
    #expect(!json.contains(fixture.path))
    #expect(try JSONDecoder().decode(TimingReview.self, from: Data(json.utf8)) == report)
    let summary = try Engine.run(arguments)
    #expect(summary.contains("3 state changes rejected"))
    #expect(summary.contains("1 overloaded block •") && summary.contains("1 extra drain •"))
    let single = try Engine.run(Array(arguments.dropLast()) + ["1"])
    #expect(single.contains("1 frame per callback"))
    #expect(report.updates == 38 && report.intraFrameDrains == 1)
    for bad in [["--block-frames", "0"], ["--block-frames", "4097"], ["--block-frames", "nan"],
                ["--json", "--json"], ["--events"], ["--block-frames"], ["--out", states.path]] {
        #expect(throws: StudioError.self) { try Engine.run(["timing", states.path] + bad) }
    }
}
