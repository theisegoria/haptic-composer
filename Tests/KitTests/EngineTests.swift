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

@Test func stickSlipSharesSlideRulesAndGainAndPreservesOldSlides() throws {
    var slide = Event(kind: .slide, time: 0, speedMps: 0.2, duration: 0.45)
    func render(_ event: Event, gain: Double = 1) throws -> [Int8] {
        try Bake(project(Bench(schemaVersion: 1, busGains: ["slide": gain], events: [event]))).samples
    }
    let original = try render(slide)
    slide.stickSlip = false
    #expect(try render(slide) == original)
    slide.stickSlip = true
    let bursts = try render(slide)
    #expect(bursts != original && bursts.contains { $0 != 0 })
    #expect(try render(slide) == bursts)
    #expect(try render(slide, gain: 0).allSatisfy { $0 == 0 })
    slide.speedMps = 0
    #expect(try render(slide).allSatisfy { $0 == 0 })
    #expect(throws: StudioError.self) { try render(Event(kind: .roll, time: 0, stickSlip: true)) }
    var p = Project()
    p.bench.kind = "slide"
    p.bench.singleEvent = true
    p.bench.stickSlip = true
    let loaded = try Project.read(JSONEncoder().encode(p))
    #expect(try Bake(loaded).recipes.first?.voice == UInt32(HC_STICK_SLIP))
    p.bench.kind = "impact"
    #expect(try Bake(p).recipes.first?.voice == UInt32(HC_IMPACT))
}

@Test func stickSlipBurstsAreIndependentOfQueueAndRenderBlockSize() {
    func render(_ block: Int, queued: Bool) -> [Int8] {
        var d = hc_director()
        hc_init(&d, 29)
        let kind = UInt32(HC_STICK_SLIP)
        let ok = queued ? hc_director_post_contact(&d, kind, 145, 0.02, 0.75, 0, 0.4, 133)
                        : hc_fire(&d, kind, 145, 0.02, 0.75, 0, 0.4, 133)
        #expect(ok == 1)
        var result = [Int8](repeating: 0, count: 2560)
        result.withUnsafeMutableBufferPointer { samples in
            for i in stride(from: 0, to: 1280, by: block) {
                hc_render(&d, samples.baseAddress! + 2*i, UInt32(min(block,1280-i)))
            }
        }
        return result
    }
    let direct = render(1280, queued: false)
    #expect(direct.suffix(160).allSatisfy { $0 == 0 })
    for block in [1, 31, 32, 127] { #expect(render(block, queued: true) == direct) }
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

@Test func cancelledBenchRefreshStopsBeforeRendering() async throws {
    let load = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try Engine.Session(Project())
    }
    do {
        _ = try await load.value
        Issue.record("A cancelled bench refresh still produced a session.")
    } catch is CancellationError {}
}

@Test func cancelledDirectExportsLeaveExistingFilesAndNewDestinationsAlone() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let prior = Data("previous authored output".utf8)
    for ext in ["tactiletrigger", "tactilepattern", "s8", "tactilelibrary"] {
        let destination = root.appendingPathComponent("Bench." + ext)
        if ext != "tactilelibrary" { try prior.write(to: destination) }
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try Engine.export(Project(), as: ext, to: destination)
        }
        do {
            try await job.value
            Issue.record("A cancelled .\(ext) export completed.")
        } catch is CancellationError {}
        if ext != "tactilelibrary" {
            #expect(try Data(contentsOf: destination) == prior)
        } else {
            #expect(!fm.fileExists(atPath: destination.path))
        }
    }
}

@Test func cancellingAContactLibraryStopsReadingInputsAndRemovesStaging() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent("Contacts.tactilelibrary")
    let job = Task {
        var reads = [Int]()
        do {
            try Engine.writeLibrary(Project(), count: 4, output: output) { index in
                reads.append(index)
                // The first clip is already in staging when the second input arrives.
                if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                return ("Contact \(index)", nil)
            }
            Issue.record("A cancelled batch published a library.")
        } catch is CancellationError {}
        return reads
    }
    let reads = try await job.value
    #expect(reads == [0, 1])
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    try Engine.library(current: Project(), rules: nil, events: nil, output: output)
    #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent("index.json").path))
}

@Test func directExportsReuseOnlyMatchingPreviews() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    var source = try project(Bench.demo)
    source.inputName = "Authored.json"
    let original = try Engine.Session(source)
    var edited = source
    edited["gain"] = 0
    var single = source
    single.bench.singleEvent = true
    single.bench.kind = "slide"
    var continuous = source
    continuous.bench.states = StateMix()
    #expect(original.matchingBake(for: source) != nil)
    #expect(original.matchingBake(for: edited) == nil)
    #expect(original.matchingBake(for: single) == nil)
    #expect(original.matchingBake(for: continuous) == nil)

    for (index, current) in [source, edited, single, continuous].enumerated() {
        let preview = try Engine.Session(current)
        for format in ["tactilepattern", "tactiletrigger", "tactilelibrary", "s8"] {
            func files(_ label: String, _ session: Engine.Session?) throws -> [String: Data] {
                let url = root.appendingPathComponent("\(index)-\(label).\(format)")
                try Engine.export(current, as: format, to: url, reusing: session)
                if format != "tactilelibrary" { return [format: try Data(contentsOf: url)] }
                let files = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
            }
            if format == "tactilepattern", current.bench.states != nil {
                #expect(throws: StudioError.self) { try files("unsupported", original) }
                continue
            }
            let rendered = try files("fresh", nil)
            #expect(try files("matched", preview) == rendered)
            #expect(try files("prior", original) == rendered)
            if index == 1 && format == "s8" { #expect(rendered[format]?.allSatisfy { $0 == 0 } == true) }
        }
    }
}

@Test func commandExportsUseTheEditorsEncodersIncludingContinuousStates() throws {
    let write: (Project, String, URL) throws -> Void = Engine.export(_:as:to:)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("Author.hapticrules")
    var author = try project(Bench(schemaVersion: 1, events: [Event(kind: .slide, time: 0.1, duration: 0.25)]))
    author.name = "Bench 1"
    try author.encoded().write(to: source)
    for format in ["tactilepattern", "tactiletrigger", "s8", "tactilelibrary"] {
        let editor = directory.appendingPathComponent("Editor." + format)
        let output = directory.appendingPathComponent("CLI." + format.uppercased())
        try write(author, format, editor)
        _ = try Engine.run(["export", source.path, "--out", output.path])
        if format == "tactilelibrary" {
            let files = try FileManager.default.contentsOfDirectory(atPath: editor.path).sorted()
            #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).sorted() == files)
            for file in files {
                #expect(try Data(contentsOf: output.appendingPathComponent(file)) == Data(contentsOf: editor.appendingPathComponent(file)))
            }
        } else {
            #expect(try Data(contentsOf: output) == Data(contentsOf: editor))
        }
    }
    author.bench.states = StateMix()
    try author.encoded().write(to: source)
    let drive = directory.appendingPathComponent("CLI.S8")
    _ = try Engine.run(["export", source.path, "--out", drive.path])
    #expect(try Data(contentsOf: drive) == Data(Bake(author).samples.map { UInt8(bitPattern: $0) }))
    let pattern = directory.appendingPathComponent("CLI.TACTILEPATTERN")
    let previous = try Data(contentsOf: pattern)
    #expect(throws: StudioError.self) { try Engine.run(["export", source.path, "--out", pattern.path]) }
    #expect(try Data(contentsOf: pattern) == previous)
}

@Test func commandExportsProtectProjectsAndInputAliases() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let source = directory.appendingPathComponent("Author.hapticrules")
    let other = directory.appendingPathComponent("Other.hapticrules")
    var author = Project()
    author.name = "Keep these edits"
    let original = try author.encoded()
    try original.write(to: source)
    _ = try Engine.run(["demo", "--out", other.path])
    let demo = try Project().encoded()
    #expect(try Data(contentsOf: other) == demo)
    #expect(throws: (any Error).self) { try Engine.run(["demo", "--out", source.path]) }
    for (command, ext) in [("export", "tactilepattern"), ("trigger", "tactiletrigger"), ("render", "s8")] {
        let symbolic = directory.appendingPathComponent("Symlink." + ext)
        let linked = directory.appendingPathComponent("Hardlink." + ext)
        try fm.createSymbolicLink(at: symbolic, withDestinationURL: source)
        try fm.linkItem(at: source, to: linked)
        for output in [source, other, symbolic, linked] {
            #expect(throws: StudioError.self) { try Engine.run([command, source.path, "--out", output.path]) }
            #expect(try Data(contentsOf: source) == original)
            #expect(try Data(contentsOf: other) == demo)
            #expect(try Data(contentsOf: output) == (output == other ? demo : original))
        }
        #expect(try fm.destinationOfSymbolicLink(atPath: symbolic.path) == source.path)
    }
    let events = directory.appendingPathComponent("Input.json")
    let alias = directory.appendingPathComponent("Events.s8")
    let input = try JSONEncoder().encode(Bench.demo)
    try input.write(to: events)
    try fm.linkItem(at: events, to: alias)
    #expect(throws: StudioError.self) {
        try Engine.run(["render", source.path, "--events", events.path, "--out", alias.path])
    }
    #expect(try Data(contentsOf: alias) == input)
}

@Test func commandExportsPreservePinnedAssetsAcrossUndoAndRedo() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let rules = root.appendingPathComponent("Source.hapticrules")
    let author = try Project().encoded()
    try author.write(to: rules)
    let via = root.appendingPathComponent("via")
    try fm.createSymbolicLink(at: via, withDestinationURL: root)
    let alias = root.appendingPathComponent("ProjectAlias/Source.hapticrules")
    try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: alias, withDestinationURL: rules)
    for (command, format) in [("render","s8"), ("export","tactilepattern"), ("trigger","tactiletrigger")] {
        let pinned = root.appendingPathComponent("Original." + format)
        let original = Data("authored \(format)".utf8)
        try original.write(to: pinned)
        var history = try HistoryTimeline(data: author, tool: Studio.cli)
        history.enable()
        try history.link(HistoryReference.make(file: pinned, relativeTo: rules, kind: "reference", role: "original"))
        for state in ["active", "redo", "undo"] {
            if state == "redo" { try history.undo() }
            if state == "undo" { try history.redo(); try history.unlink(role: "original") }
            let archive = try history.encoded()
            try archive.write(to: rules)
            for (input, output) in [(rules, pinned), (rules, via.appendingPathComponent(pinned.lastPathComponent)), (alias, pinned)] {
                #expect(throws: StudioError.self) { try Engine.run([command, input.path, "--out", output.path]) }
                #expect(try Data(contentsOf: pinned) == original)
                #expect(try Data(contentsOf: rules) == archive)
            }
        }
        let ordinary = root.appendingPathComponent("Output." + format)
        try original.write(to: ordinary)
        _ = try Engine.run([command, rules.path, "--out", ordinary.path])
        #expect(try Data(contentsOf: ordinary) != original)
    }
}

@Test func editorExportsPreserveSavedAndUnsavedPinsAndReportManifests() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let rules = root.appendingPathComponent("Source.hapticrules")
    let drive = root.appendingPathComponent("Drive.s8")
    let report = root.appendingPathComponent("R2.json")
    let bundle = root.appendingPathComponent("Review", isDirectory: true)
    let manifest = bundle.appendingPathComponent("manifest.json")
    let original = Data("preserve".utf8)
    try fm.createDirectory(at: bundle, withIntermediateDirectories: false)
    for file in [drive, report, manifest] { try original.write(to: file) }
    let author = try Project().encoded()
    try author.write(to: rules)
    var history = try HistoryTimeline(data: author, tool: Studio.cli)
    history.enable()
    try history.link(HistoryReference.make(file: bundle, relativeTo: rules, kind: "review", role: "folder"))
    try history.link(HistoryReference.make(file: drive, relativeTo: rules, kind: "preview", role: "reference"))
    let archive = try history.encoded()
    try archive.write(to: rules)
    // Branching removed the saved drive from live history. The report is only in live redo.
    try history.undo()
    try history.link(HistoryReference.make(file: report, relativeTo: rules, kind: "trial", role: "reference"))
    try history.undo()
    let live = history
    for file in [drive, report, manifest] {
        await #expect(throws: StudioError.self) {
            try await Engine.writeEditorExport(to: file, document: { (rules, live) }) { staged in
                if file == drive { try Engine.export(Project(), to: staged) }
                else { try Data("{}".utf8).write(to: staged) }
            }
        }
        #expect(try Data(contentsOf: file) == original)
    }
    #expect(try Data(contentsOf: rules) == archive)
    let marker = root.appendingPathComponent("linked")
    await #expect(throws: StudioError.self) {
        try await Engine.writeEditorExport(to: report, document: {
            (rules, FileManager.default.fileExists(atPath: marker.path) ? live : nil)
        }) { staged in
            try Data("{}".utf8).write(to: staged)
            try Data().write(to: marker)
        }
    }
    #expect(fm.fileExists(atPath: marker.path))
    #expect(try Data(contentsOf: report) == original)
}

@Test func editorExportsCheckReplacementAndCleanUpCancelledWrites() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("Output.s8")
    let arrival = Data("new edits".utf8)
    for gain in [0.0, 1.0] {
        try await Engine.writeEditorExport(to: file, document: { (nil, nil) }) { staged in
            var project = Project()
            project["gain"] = gain
            try Engine.export(project, to: staged)
        }
        #expect(try Data(contentsOf: file).allSatisfy { $0 == 0 } == (gain == 0))
    }
    await #expect(throws: StudioError.self) {
        try await Engine.writeEditorExport(to: file, document: { (nil, nil) }) { staged in
            try Engine.export(Project(), to: staged)
            try arrival.write(to: file, options: .atomic)
        }
    }
    let job = Task {
        try await Engine.writeEditorExport(to: file, document: { (nil, nil) }) { staged in
            try Engine.export(Project(), to: staged)
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(try Data(contentsOf: file) == arrival)
    #expect(try fm.contentsOfDirectory(atPath: root.path) == [file.lastPathComponent])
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

@Test func benchScopeFollowsTheMixAndCanIsolateASide() throws {
    let impact = Event(kind: .impact, time: 0, duration: 0.15, pan: -1)
    let slide = Event(kind: .slide, time: 0.005, duration: 0.12, pan: 1)
    let p = try project(Bench(schemaVersion: 1, busGains: ["slide":0], events: [impact,slide]))
    let bake = try Bake(p)
    let session = try Engine.Session(p)
    let automatic = session.plot(at: 0.05)
    let left = session.plot(at: 0.05, channel: .left)
    let right = session.plot(at: 0.05, channel: .right)
    #expect(automatic.channel == .left && automatic.signal == left.signal)
    #expect(left.leftPeak > 0 && left.rightPeak == 0)
    #expect(right.channel == .right && right.peak == 0 && right.spectrum.allSatisfy { $0 == 0 })
    #expect(right.signal.allSatisfy { $0 == 0 } && right.steps.allSatisfy { $0 == 0 })
    #expect(left.signal == (0..<120).map { bake.scope[2*$0] })
    #expect(left.steps == (0..<120).map { Float(bake.samples[2*$0])/127 })
    #expect(left.peak == Double(automatic.leftPeak))
    #expect(left.spectrum == automatic.spectrum && left.spectrum.contains { $0 > 0 })
    #expect(session.matchingBake(for: p)?.samples == bake.samples)
}

@Test func benchScopeKeepsChannelTimingAndSpectra() throws {
    // Exercise minimum-length contacts, a full 384-sample window and late scrubbing.
    for duration in [0.005, 0.025, 0.128, 0.32] {
        let p = try project(Bench(schemaVersion:1, events:[
            Event(kind:.slide,time:0,speedMps:1.2,duration:duration,pan:0.7)
        ]))
        let bake = try Bake(p), session = try Engine.Session(p)
        let count = min(384,bake.frames)
        for progress in [0.0, 0.53, 1.0] {
            let auto = session.plot(at: progress)
            #expect(auto.channel == .right && auto.rightPeak > auto.leftPeak)
            let frame = min(bake.frames - 1,Int(progress * Double(bake.frames)))
            let base = min(bake.frames-count,max(0,frame-count/4))
            for side in [BenchPlot.Channel.left, .right] {
                let plot = session.plot(at: progress, channel: side)
                let start = Int((plot.start * 3000).rounded())
                #expect(plot.signal == plot.signal.indices.map { bake.scope[2*(start+$0)+side.rawValue] })
                #expect(plot.steps == plot.steps.indices.map { Float(bake.samples[2*(start+$0)+side.rawValue])/127 })
                #expect(plot.spectrum.count == 97)
                // An independent direct DFT catches lane, phase and normalization errors.
                for bin in plot.spectrum.indices {
                    var re = 0.0, im = 0.0
                    for i in 0..<count {
                        let hann = 0.5 - 0.5*cos(2 * Double.pi * Double(i)/Double(count-1))
                        let value = Double(bake.scope[2*(base+i)+side.rawValue]) * hann
                        let phase = 2 * Double.pi * Double(bin*i)/384
                        re += value*cos(phase)
                        im -= value*sin(phase)
                    }
                    let expected = hypot(re,im)*4/Double(count)
                    #expect(abs(Double(plot.spectrum[bin]) - expected) < 1e-6)
                }
            }
        }
    }
    let demo = try Engine.Session(Project())
    #expect(demo.plot(at: .nan).signal == demo.plot(at: 0).signal)
    #expect(demo.plot(at: .greatestFiniteMagnitude).signal == demo.plot(at: 1).signal)
    #expect(demo.plot(at: 0).channel == .left)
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

@Test func indexedRecipesMatchTheInspectorsFirstRuleAcrossConditionsAndReordering() throws {
    let rules = [
        ContactRule(id: "plain", kind: "impact"),
        ContactRule(id: "wood", kind: "impact", material: "wood"),
        ContactRule(id: "impact-accent", kind: "impact", tag: "accent"),
        ContactRule(id: "first", kind: "impact", material: "wood", tag: "accent"),
        ContactRule(id: "second", kind: "impact", material: "wood", tag: "accent"),
        ContactRule(id: "slide", kind: "slide", material: "wood", tag: "accent"),
        ContactRule(id: "roll", kind: "roll", material: "cork", tag: "足音"),
        ContactRule(id: "case", kind: "impact", tag: "Accent"),
        ContactRule(id: "custom", kind: "impact", material: "Accent")
    ]
    var project = Project()
    let materials: [String?] = [nil, "wood", "cork", "steel", "Accent"]
    let tags: [String?] = [nil, "accent", "Accent", "足音", "wood"]
    for saved in [rules, Array(rules.reversed()), []] {
        project.bench.rules = saved
        let context = try RecipeContext(project, source: .demo)
        let ordered = project.bench.orderedRules
        for kind in Contact.allCases {
            for material in materials {
                for tag in tags {
                    let event = Event(kind: kind, time: 0, materialA: "cork", materialB: material, tag: tag)
                    let expected = ordered.first {
                        $0.kind == kind.rawValue && ($0.material == nil || $0.material == (material ?? "wood"))
                            && ($0.tag == nil || $0.tag == tag)
                    }
                    #expect(context.rule(for: event) == expected)
                }
            }
        }
    }
}

@Test func ruleTagConditionsSelectTheMostSpecificRecipe() throws {
    var p = Project()
    var bench = p.bench
    let legacy = bench.orderedRules.map(\.id)
    var wood = ContactRule(id: "wood", kind: "impact", material: "wood")
    wood.gain = 0.5
    var boss = ContactRule(id: "boss", kind: "impact", tag: "boss")
    boss.gain = 0.25
    boss.pitch = 2
    var bossStone = ContactRule(id: "boss-stone", kind: "impact", material: "stone", tag: "boss")
    bossStone.gain = 0.125
    bench.rules += [wood, boss, bossStone]
    #expect(bench.orderedRules.map(\.id) == ["boss-stone", "boss", "wood"] + legacy)
    p.bench = bench
    #expect(p.version == 2)
    let events = [
        Event(kind: .impact, time: 0),
        Event(kind: .impact, time: 0.1, tag: "boss"),
        Event(kind: .impact, time: 0.2, materialB: "stone", tag: "boss"),
        Event(kind: .impact, time: 0.3, materialB: "stone"),
        Event(kind: .impact, time: 0.4, tag: "minion"),
        Event(kind: .slide, time: 0.5, tag: "boss"),
        Event(kind: .impact, time: 0.6, tag: "Boss")
    ]
    p.input = try JSONEncoder().encode(Bench(schemaVersion: 1, events: events))
    let tagged = try Bake(p).recipes
    var plain = p
    plain.bench.rules.removeAll { ["wood", "boss", "boss-stone"].contains($0.id) }
    #expect(plain.version == 1)
    let base = try Bake(plain).recipes
    func ratio(_ i: Int) -> Double { tagged[i].level / base[i].level }
    #expect(abs(ratio(0) - 0.5) < 1e-12 && tagged[0].hz == base[0].hz)
    #expect(abs(ratio(1) - 0.25) < 1e-12 && abs(tagged[1].hz / base[1].hz - 2) < 1e-12)
    #expect(abs(ratio(2) - 0.125) < 1e-12 && tagged[2].hz == base[2].hz)
    #expect(ratio(3) == 1 && tagged[3].hz == base[3].hz)
    #expect(abs(ratio(4) - 0.5) < 1e-12)
    #expect(ratio(5) == 1 && tagged[5].hz == base[5].hz)
    #expect(abs(ratio(6) - 0.5) < 1e-12)

    let copy = try Project.read(p.encoded())
    #expect(copy == p && copy.bench.rules.first { $0.id == "boss" }?.tag == "boss")
    let text = String(decoding: try p.encoded(), as: UTF8.self)
    #expect(text.contains("\"tag\" : \"boss\""))
    let downgraded = text.replacingOccurrences(of: "\"version\" : 2", with: "\"version\" : 1")
    #expect(downgraded != text)
    #expect(throws: StudioError.self) { try Project.read(Data(downgraded.utf8)) }
    let plainText = String(decoding: try plain.encoded(), as: UTF8.self)
    #expect(!plainText.contains("\"tag\"") && !plainText.contains("eventTag") && plain.bench == Workbench())
}

@Test func tagValidationAndSingleContactTag() throws {
    #expect(ContactRule.tag(from: "  boss \n") == "boss" && ContactRule.tag(from: " \t ") == nil)
    #expect(ContactRule.tag(from: String(repeating: "x", count: 80))?.count == 64)
    #expect(ContactRule.isTag("heavy armour") && !ContactRule.isTag("") && !ContactRule.isTag(" a")
            && !ContactRule.isTag("a\nb") && !ContactRule.isTag(String(repeating: "x", count: 65)))
    for bad in ["", " boss", "boss ", String(repeating: "x", count: 65)] {
        var p = Project()
        var bench = p.bench
        bench.rules.append(ContactRule(id: "t", kind: "impact", tag: bad))
        p.bench = bench
        #expect(throws: StudioError.self) { try p.encoded() }
        var q = Project()
        q.bench.eventTag = bad
        #expect(throws: StudioError.self) { try q.encoded() }
        let input = try project(Bench(schemaVersion: 1, events: [Event(kind: .impact, time: 0, tag: bad)]))
        #expect(throws: StudioError.self) { try Bake(input) }
    }
    let json = #"{"schemaVersion":1,"events":[{"kind":"impact","time":0,"tag":"boss"},{"kind":"impact","time":0.1}]}"#
    let decoded = try JSONDecoder().decode(Bench.self, from: Data(json.utf8))
    #expect(decoded.events.map(\.tag) == ["boss", nil])
    #expect(!String(decoding: try JSONEncoder().encode(Bench.demo), as: UTF8.self).contains("tag"))

    var p = Project()
    var bench = p.bench
    bench.singleEvent = true
    var quiet = ContactRule(id: "quiet", kind: "impact", tag: "quiet")
    quiet.gain = 0.5
    bench.rules.append(quiet)
    p.bench = bench
    let untagged = try Bake(p)
    p.bench.eventTag = "quiet"
    let tagged = try Bake(p)
    #expect(abs(tagged.recipes[0].level / untagged.recipes[0].level - 0.5) < 1e-12)
    #expect(try Project.read(p.encoded()).bench.eventTag == "quiet")
    p.bench.eventTag = nil
    p.bench.rules.removeAll { $0.id == "quiet" }
    var single = Project()
    single.bench.singleEvent = true
    let restored = try Bake(p).samples, original = try Bake(single).samples
    #expect(p.version == 1 && restored == original)
}

@Test func bakeDrainsMoreSimultaneousContactsThanTheQueueHolds() throws {
    let hits = (0..<100).map { Event(kind: .impact, time: $0 < 80 ? 0.05 : 0.2, dropM: 0.1 + 0.01 * Double($0)) }
    let p = try project(Bench(schemaVersion: 1, events: hits))
    let mix = try Bake(p)
    #expect(mix.peakVoices == 16 && mix.stolen == 84)
    // Reference: the same recipes fired directly at their frames.
    var d = hc_director()
    hc_init(&d, 789)
    var expected = [Int8](repeating: 0, count: mix.samples.count)
    expected.withUnsafeMutableBufferPointer { raw in
        var frame = 0
        func render(to end: Int) {
            while frame < end {
                let n = min(32, end - frame)
                hc_render(&d, raw.baseAddress! + 2 * frame, UInt32(n))
                frame += n
            }
        }
        for r in mix.recipes {
            render(to: r.start)
            #expect(hc_fire(&d, r.kind.bus, Float(r.hz), Float(r.decay), Float(r.level),
                            Float(r.pan), Float(r.duration), Float(r.grains)) != 0)
        }
        render(to: mix.frames)
    }
    #expect(expected == mix.samples && Int(d.stolen) == mix.stolen)
}

@Test func renderEventFileMatchesTheSampledStickSlipLibrary() throws {
    let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
    let source = examples.appendingPathComponent("StickSlip.json")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root, withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    let clip = root.appendingPathComponent("StickSlip.s8")
    let library = root.appendingPathComponent("Library")
    let settings = root.appendingPathComponent("Single.hapticrules")
    var project = Project()
    project.bench.singleEvent = true
    try project.encoded().write(to:settings)
    let command = ["render",settings.path,"--events",source.path,"--out",clip.path]
    _ = try Engine.run(command)
    let rendered = try Data(contentsOf:clip)
    #expect(rendered.count == 5400)
    #expect(rendered[2400..<3000].allSatisfy { $0 == 0 })
    #expect(rendered[0..<2400] != rendered[3000..<5400])
    _ = try Engine.run(["bake","--rules",settings.path,"--events",source.path,"--library",library.path])
    let wav = try Data(contentsOf:library.appendingPathComponent("contact-0001.wav"))
    try #require(wav.count == 44 + 2 * rendered.count)
    let unpacked = Data(stride(from:45,to:wav.count,by:2).map { wav[$0] })
    #expect(unpacked == rendered)
    let inputs = root.appendingPathComponent("Local.json")
    let alias = root.appendingPathComponent("Alias.s8")
    try FileManager.default.copyItem(at:source,to:inputs)
    try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:inputs)
    for out in [inputs,alias,settings] {
        #expect(throws:StudioError.self) {
            try Engine.run(["render",settings.path,"--events",inputs.path,"--out",out.path])
        }
    }
    #expect(try Data(contentsOf:inputs) == Data(contentsOf:source))
    #expect(try Project.read(Data(contentsOf:settings)).bench.singleEvent)
}

@Test func rejectedEventsIdentifyTheirFileAndOriginalArrayPositionBeforePublication() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let events = root.appendingPathComponent("Events")
    try FileManager.default.createDirectory(at:events,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    let file = events.appendingPathComponent("Broken.json")
    let library = root.appendingPathComponent("Contacts")
    let rules = root.appendingPathComponent("Source.hapticrules")
    let drive = root.appendingPathComponent("Current.s8")
    try Project().encoded().write(to:rules)
    let previous = Data([1,2,3])
    try previous.write(to:drive)
    for (event,key) in [
        (#"{"kind":"slide","time":0,"stickSlip":"yes"}"#,"events[1].stickSlip"),
        (#"{"kind":"roll","time":0,"stickSlip":true}"#,"events[1].stickSlip"),
        (#"{"kind":"slide"}"#,"events[1].time"),
        (#"{"kind":"slide","time":0,"materialA":"missing"}"#,"events[1]")
    ] {
        let json = #"{"schemaVersion":1,"events":[{"kind":"slide","time":1},\#(event)]}"#
        try Data(json.utf8).write(to:file)
        for args in [["render",rules.path,"--events",file.path,"--out",drive.path],
                     ["bake","--rules",rules.path,"--events",events.path,"--library",library.path]] {
            do {
                _ = try Engine.run(args)
                Issue.record("Accepted invalid contact data")
            } catch let error as StudioError {
                #expect(error.message.contains("Broken") && error.message.contains(key))
            }
            #expect(try Data(contentsOf:drive) == previous)
            #expect(!FileManager.default.fileExists(atPath:library.path))
        }
    }
}

@Test(arguments: [false, true])
func mutedSlidesCannotDisplaceTheOnlyActiveImpact(stickSlip: Bool) throws {
    let impact = Event(kind: .impact, time: 0, duration: 0.12, pan: -1, gain: 0.2)
    let slide = Event(kind: .slide, time: 0, speedMps: 4, duration: 0.12, pan: 1, stickSlip: stickSlip)
    let bench = Bench(schemaVersion: 1, busGains: ["slide": 0],
                      events: [impact] + Array(repeating: slide, count: Int(HC_VOICES)))
    let source = try project(bench)
    let mix = try Bake(source)
    let isolated = try Bake(project(Bench(schemaVersion: 1, events: [impact])))
    #expect(mix.stolen == 1 && mix.peakVoices == Int(HC_VOICES))
    #expect(mix.scope == isolated.scope)
    #expect(mix.samples.contains { $0 != 0 })
    for block in [1, 31, 127, 4096] {
        let split = try Bake(source, blockFrames: block)
        #expect(split.samples == mix.samples && split.scope == mix.scope)
    }
}

@Test func stealingUsesTheBusGainAtTheTimeOfAdmission() {
    // The impact is weaker before mixing. Change the slide gain only after
    // filling all 16 voices. A final hard-right contact competes for one slot.
    for (gain, keepsImpact) in [(Float(0.1), true), (1, false)] {
        var d = hc_director()
        hc_init(&d, 81)
        #expect(hc_fire(&d, UInt32(HC_IMPACT), 160, 0.025, 0.3, -1, 0.2, 60) == 1)
        for _ in 1..<HC_VOICES {
            #expect(hc_fire(&d, UInt32(HC_STICK_SLIP), 160, 0.025, 0.7, 1, 0.2, 60) == 1)
        }
        #expect(hc_gain(&d, UInt32(HC_SLIDE), gain) == 1)
        #expect(hc_fire(&d, UInt32(HC_ROLL), 160, 0.025, 0.75, 1, 0.2, 60) == 2)
        var stereo = [Int8](repeating: 0, count: 128)
        hc_render(&d, &stereo, 64)
        let left = stride(from: 0, to: stereo.count, by: 2).contains { stereo[$0] != 0 }
        #expect(left == keepsImpact)
        #expect(d.stolen == 1)
    }
}
