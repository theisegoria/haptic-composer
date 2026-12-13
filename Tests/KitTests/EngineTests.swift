import Foundation
import Testing
import HapticRuntime
@testable import StudioKit

private func project(_ bench: Bench) throws -> Project {
    var p = Project()
    p.input = try JSONEncoder().encode(bench)
    return p
}

@Test func seededMixAndMute() throws {
    let a = try Bake(Project()), b = try Bake(Project())
    #expect(a.samples == b.samples)
    #expect(a.samples.contains { $0 > 0 })
    #expect(a.samples.contains { $0 < 0 })
    #expect(!a.samples.contains(-128))
    #expect(a.peakVoices >= 2)
    var p = Project()
    p["gain"] = 0
    let silence = try Bake(p)
    #expect(silence.samples.allSatisfy { $0 == 0 })
    var bench = Bench.demo
    bench.busGains = Dictionary(uniqueKeysWithValues: Contact.allCases.map { ($0.rawValue, 0) })
    let muted = try Bake(project(bench))
    #expect(muted.samples.allSatisfy { $0 == 0 })
}

@Test func eventPhysicsAndPan() throws {
    let a = Event(kind: .impact, time: 0, materialB: "rubber", dropM: 0.12)
    let b = Event(kind: .impact, time: 0.08, materialB: "steel", dropM: 1.35)
    var p = try project(Bench(schemaVersion: 1, events: [b,a]))
    p["pan"] = -1
    let mix = try Bake(p)
    #expect(mix.recipes[0].hz < mix.recipes[1].hz)
    #expect(mix.recipes[0].decay < mix.recipes[1].decay)
    #expect(mix.recipes[0].level < mix.recipes[1].level)
    #expect(mix.recipes[1].start == 240)
    #expect(stride(from: 1, to: mix.samples.count, by: 2).allSatisfy { mix.samples[$0] == 0 })
    #expect(mix.samples.contains { $0 != 0 })
}

@Test func admissionAndInvalidDescriptors() throws {
    let hit = Event(kind: .impact, time: 0)
    let mix = try Bake(project(Bench(schemaVersion: 1, events: Array(repeating: hit, count: 23))))
    #expect(mix.peakVoices == 16)
    #expect(mix.stolen == 7)
    for bad in [Event(kind: .roll, time: -1), Event(kind: .slide, time: 0, materialA: "missing"),
                Event(kind: .impact, time: 0, massKg: -1), Event(kind: .detent, time: 60)] {
        let input = try project(Bench(schemaVersion: 1, events: [bad]))
        #expect(throws: StudioError.self) { try Bake(input) }
    }
}

@Test func nativeRenderingIsBlockIndependent() {
    func render(block: Int) -> [Int8] {
        var d = hc_director()
        hc_init(&d, 45)
        #expect(hc_fire(&d, 0, .nan, 0.03, 0.8, 0, 0.2, 60) == 0)
        #expect(hc_fire(&d, 1, 125, 0.03, 0.8, 0, 0.2, 60) == 1)
        var result = [Int8](repeating: 0, count: 1280)
        result.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: 640, by: block) {
                hc_render(&d, p.baseAddress! + 2*i, UInt32(min(block,640-i)))
            }
        }
        return result
    }
    let report = render(block: 32)
    #expect(report == render(block: 31))
    #expect(report == render(block: 640))
    #expect(report.suffix(80).allSatisfy { $0 == 0 })
}

@Test func libraryAndTriggerRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("bench.json")
    let output = root.appendingPathComponent("Library")
    try JSONEncoder().encode(Bench.demo).write(to: source)
    let p = Project()
    let count = try Engine.library(p, events: source, output: output)
    #expect(count == 1)
    #expect(throws: StudioError.self) { try Engine.library(p, events: source, output: output) }
    let index = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("index.json"))) as? [String: Any]
    let entries = try #require(index?["entries"] as? [[String: Any]])
    #expect(entries.count == 2)
    for entry in entries {
        let file = try #require(entry["file"] as? String)
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent(file))) as? [String: Any]
        #expect(document?["schemaVersion"] as? Int == 1)
    }
    let drive = try Bake(p)
    let wave = try Data(contentsOf: output.appendingPathComponent("contact-0001.wav"))
    #expect(wave.count == drive.frames * 4 + 44)
    #expect(drive.samples.indices.allSatisfy { Int8(bitPattern: wave[45+2*$0]) == drive.samples[$0] })
    let strengths = Engine.resistance(p)
    #expect(strengths.count == 10 && strengths[3] == 6 && strengths[7] == 6)
}

@Test func everyViewHandlesShortInput() throws {
    let p = try project(Bench(schemaVersion: 1, events: [Event(kind: .detent, time: 0, duration: 0.005)]))
    for mode in Engine.modes.indices {
        let preview = try Engine.preview(p, mode: mode, time: 1)
        #expect(!preview.mesh.vertices.isEmpty)
        #expect(preview.curves.count == 2)
    }
}

@Test func editorExportAndTiming() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let p = try project(Bench(schemaVersion: 1, events: [Event(kind: .slide, time: 0.25, duration: 0.81)]))
    let session = try Engine.Session(p)
    #expect(session.preview(mode: 1, time: 0.2).duration == 1.06)
    for ext in ["tactilepattern", "tactiletrigger", "tactilelibrary", "s8"] {
        let output = folder.appendingPathComponent("Test." + ext)
        try Engine.export(p, as: ext, to: output)
        #expect(FileManager.default.fileExists(atPath: output.path))
        if ext == "tactilelibrary" {
            #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent("index.json").path))
        } else if ext == "s8" {
            #expect(try Data(contentsOf: output).count == 6360)
        }
    }
}

@Test func controllerBlocksUseTwoChannelsAndFlushFilterTail() throws {
    let p = Project()
    let reference = try Bake(p)
    var stream = try ControllerStream(project: p)
    #expect(ControllerStream.rate == 3000)
    #expect(ControllerStream.channels == 2)
    #expect(ControllerStream.reportFrames == 32)
    #expect(stream.frameCount == reference.frames)
    var output = [Float]()
    var queuedFrames = 0
    var drained = false
    var didWait = false
    for _ in 0..<((reference.frames/32 + 6) * 2) {
        let step = try stream.advance(running: true, bufferedMS: Double(queuedFrames)/3,
                                      periodUS: 10666.66667) { block in
            #expect(block.count.isMultiple(of: 64))
            #expect(block.count <= 256)
            #expect(block.allSatisfy { (-1...1).contains($0) })
            let accepted = block.count/2 - (output.isEmpty ? 14 : 0)
            output.append(contentsOf: block)
            queuedFrames += accepted
            return accepted
        }
        switch step {
        case .queued: continue
        case .waiting:
            didWait = true
            queuedFrames = max(0, queuedFrames-32)
        case .drained: drained = true
        }
        if drained { break }
    }
    #expect(drained && didWait)
    #expect(output.count >= reference.samples.count + 128)
    #expect(Array(output.prefix(reference.samples.count)) == reference.samples.map { Float($0)/127 })
    #expect(output.dropFirst(reference.samples.count).allSatisfy { $0 == 0 })
}

@Test func controllerStreamRejectsUnsupportedOrStoppedOutput() throws {
    var stream = try ControllerStream(project: Project())
    for (running, buffered, period) in [(false, 0.0, 10666.67), (true, -1, 10666.67),
                                        (true, 0, 10000), (true, .nan, 10666.67)] {
        #expect(throws: StudioError.self) {
            try stream.advance(running: running, bufferedMS: buffered, periodUS: period) { _ in
                Issue.record("Unexpected write")
                return 0
            }
        }
    }
    #expect(throws: StudioError.self) {
        try stream.advance(running: true, bufferedMS: 0, periodUS: 10666.67) { _ in 0 }
    }
    var p = Project()
    p["gain"] = 0
    #expect(throws: StudioError.self) { try ControllerStream(project: p) }
}

@Test func authoringChangesBenchRulesAndDial() throws {
    var p = Project()
    p.bench.singleEvent = true
    let original = try Bake(p)
    #expect(original.recipes.count == 1)
    let descriptor = p.bench.impact(mass: 0.5, height: 0.8)
    #expect(abs(descriptor.impulse - 2.9709) < 0.01)
    #expect(descriptor.milliseconds > 0)
    var r = ContactRule(id: "plank",kind: "impact",material:"wood")
    r.gain = 0.1
    p.bench.rules.append(r)
    let changed = try Bake(p)
    #expect(changed.recipes[0].level < original.recipes[0].level)
    p.bench.kind = "slide"
    p.bench.speed = 1.5
    p.bench.force = 8
    p.bench.width = 0
    p.bench.zones = [1,1.7,3,4,6,8,3,2,1,1]
    #expect(try Bake(p).recipes[0].pan == 0)
    #expect(Engine.resistance(p)[1] == 2)
    #expect(try Project.read(p.encoded()) == p)
    let plot = try Engine.Session(p).plot(at:0)
    #expect(plot.spectrum.count == 97 && plot.steps.count == 120 && plot.signal.count == 120)
    #expect(plot.steps != plot.signal)
    p.bench.zones = [8]
    #expect(throws: StudioError.self) { try Project.read(p.encoded()) }
}

@Test func singleContactLibraryMatchesThePreviewAfterSequenceImport() throws {
    var current = try project(Bench.demo)
    current.inputName = "sequence.json"
    current.name = "Single slide"
    current.bench.singleEvent = true
    current.bench.kind = "slide"
    current.bench.speed = 1.8
    let output = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("tactilelibrary")
    defer { try? FileManager.default.removeItem(at: output) }
    try Engine.export(current, as: "tactilelibrary", to: output)
    let actual = try Data(contentsOf: output.appendingPathComponent("contact-0001.wav"))
    #expect(try actual == Engine.actuatorClip(Bake(current)))
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("index.json")))
    let entries = try #require((json as? [String:Any])?["entries"] as? [[String:Any]])
    #expect(entries[0]["title"] as? String == current.name)
    #expect(entries[0]["tags"] as? [String] == ["slide"])
    current.bench.singleEvent = false
    #expect(try actual != Engine.actuatorClip(Bake(current)))
}

@Test func ruleLibraryKeepsCurrentEventsUntilExplicitlyReplaced() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    var current = try project(Bench(schemaVersion:1,events:[Event(kind:.impact,time:0)]))
    current["mass"] = 2
    current["height"] = 1.9
    var rules = try project(Bench.demo)
    rules.bench.kind = "slide"
    rules.bench.singleEvent = true
    rules.bench.rules[0].gain = 0.23
    rules["gain"] = 0.7
    rules["detent"] = 2
    for single in [true,false] {
        current.bench.singleEvent = single
        let folder = root.appendingPathComponent(single ? "single" : "sequence")
        try Engine.library(current:current,rules:rules,events:nil,output:folder)
        var expected = current
        expected.bench.rules = rules.bench.rules
        expected["gain"] = rules["gain"]
        let actual = try Data(contentsOf:folder.appendingPathComponent("contact-0001.wav"))
        #expect(try actual == Engine.actuatorClip(Bake(expected)))
        #expect(try actual != Engine.actuatorClip(Bake(current)))
        #expect(try Data(contentsOf:folder.appendingPathComponent("dial.tactiletrigger")) == Engine.trigger(rules))
    }
    let external = root.appendingPathComponent("explicit.json")
    let bytes = try JSONEncoder().encode(Bench(schemaVersion:1,events:[Event(kind:.roll,time:0.2)]))
    try bytes.write(to:external)
    let folder = root.appendingPathComponent("explicit")
    try Engine.library(current:current,rules:rules,events:external,output:folder)
    var expected = rules
    expected.input = bytes
    expected.bench.singleEvent = false
    let actual = try Data(contentsOf:folder.appendingPathComponent("contact-0001.wav"))
    #expect(try actual == Engine.actuatorClip(Bake(expected)))
}
