import Foundation
import Testing
import HapticRuntime
@testable import StudioKit

private struct ProfileIndex: Decodable {
    struct Entry: Decodable {
        let id, kind, file, category, title, summary: String
        let tags: [String]
    }
    let schemaVersion: Int
    let format: String
    let entries: [Entry]
}

private func scratchProfiles() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    return folder
}

private func document(_ file: URL) throws -> [String:Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf:file)) as? [String:Any])
}

@Test func reproducibleProfileLibraryAndPortablePaths() throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at:root) }
    let a = root.appendingPathComponent("first"), b = root.appendingPathComponent("second")
    var p = Project()
    p.bench.states = StateMix()
    // Profile export ignores contact input. A malformed event payload cannot enter the library.
    p.input = Data("invalid contact".utf8)
    var batch = ProfileBatch(p)
    try Engine.bakeProfiles(batch,from:p,to:a)
    batch.heartbeatBPM.reverse()
    batch.materials.reverse()
    try Engine.bakeProfiles(batch,from:p,to:b)
    let files = try FileManager.default.contentsOfDirectory(atPath:a.path)
    #expect(files.count == 24)
    for file in files {
        #expect(try Data(contentsOf:a.appendingPathComponent(file)) == Data(contentsOf:b.appendingPathComponent(file)))
    }
    let index = try JSONDecoder().decode(ProfileIndex.self,from:Data(contentsOf:a.appendingPathComponent("index.json")))
    #expect(index.format == "tactile.library" && index.schemaVersion == 1)
    #expect(index.entries.count == 14 && Set(index.entries.map(\.id)).count == 14)
    var referenced = Set(["index.json"])
    for entry in index.entries {
        #expect(entry.file == entry.id+".tactile"+entry.kind)
        #expect(!entry.title.isEmpty && !entry.summary.isEmpty)
        #expect(referenced.insert(entry.file).inserted)
        let doc = try document(a.appendingPathComponent(entry.file))
        #expect(doc["schemaVersion"] as? Int == 1)
        if entry.kind == "trigger" {
            let id = try #require(entry.tags.last)
            let effectList = try #require(doc["effects"] as? [[String:Any]])
            let first = try #require(effectList.first)
            let effect = try #require(first["effect"] as? [String:Any])
            let strengths = try #require(effect["strengths"] as? [Int])
            #expect(doc["format"] as? String == "tactile.trigger")
            #expect(first["side"] as? String == "right")
            #expect(first["id"] as? String == "press")
            #expect(effect["type"] as? String == "multiplePositionFeedback")
            #expect(try strengths == PressAction(material:id).compile(p.bench.materials).map(\.strength))
        } else {
            #expect(entry.kind == "pattern" && entry.category == "states")
            let tracks = try #require(doc["tracks"] as? [[String:Any]])
            let events = try #require(tracks.first?["events"] as? [[String:Any]])
            let clip = try #require(events.first?["clip"] as? [String:Any])
            let filename = try #require(clip["path"] as? String)
            #expect(tracks.count == 1 && events.count == 1)
            #expect(events[0]["type"] as? String == "audio")
            #expect(filename == entry.id+".wav" && entry.summary.contains("Finite"))
            #expect(clip["trimEnd"] as? Double == 4)
            #expect(clip["side"] as? String == "both")
            #expect(referenced.insert(filename).inserted)
            let drive = try Data(contentsOf:a.appendingPathComponent(filename))
            #expect(drive.count == 44+12000*4)
            #expect(drive.suffix(4).allSatisfy { $0 == 0 })
            #expect(drive.dropFirst(44).contains { $0 != 0 })
        }
    }
    #expect(referenced == Set(files))
    #expect(throws: StudioError.self) { try Engine.bakeProfiles(batch,from:p,to:a) }
}

@Test func isolatedProfilesAtFixedRatesMatchTheDirector() throws {
    var p = Project()
    p.bench.states = StateMix()
    for bpm in [30,60,90,140,220] {
        p.bench.states?.bpm = Double(bpm)
        let isolated = try Bake(p,isolatedState:.heartbeat)
        #expect(isolated.frames == 12000 && isolated.recipes.isEmpty && isolated.peakVoices == 0)
        var d = hc_director()
        hc_init(&d,789)
        #expect(hc_gain(&d,UInt32(HC_STATE),0.7) == 1)
        #expect(hc_director_post_state(&d,UInt32(HC_HEARTBEAT),Float(bpm),0.6,0,0) == 1)
        var raw = [Int8](repeating:0,count:24000)
        raw.withUnsafeMutableBufferPointer { buffer in
            hc_render(&d,buffer.baseAddress,11985)
            _ = hc_director_post_state(&d,UInt32(HC_HEARTBEAT),Float(bpm),0,0,0)
            hc_render(&d,buffer.baseAddress!+23970,15)
        }
        #expect(raw == isolated.samples)
        #expect(d.heartbeatCount == UInt32(ceil(4.0*Double(bpm)/60.0)))
    }
    var variants = Set<Data>()
    for rate in [12,18,30] {
        p.bench.states?.breaths = Double(rate)
        let drive = try Bake(p,isolatedState:.breathing)
        variants.insert(Engine.actuatorClip(drive))
    }
    #expect(variants.count == 3)
    var peak = 0
    for percent in [25,50,100] {
        p.bench.states?.closeness = Double(percent)/100
        let drive = try Bake(p,isolatedState:.proximity)
        let next = drive.samples.map { abs(Int($0)) }.max() ?? 0
        #expect(next > peak)
        peak = next
    }
}

@Test(arguments: [false, true])
func zeroProximityProfileMatchesTheDirector(custom: Bool) throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Input.hapticrules")
    let output = root.appendingPathComponent("Proximity")
    var project = Project(), mix = StateMix()
    mix.duration = 0.25
    mix.bearing = 1
    var curve = ProximityCurve()
    curve.rateHz = [8,9,10,11,12]
    curve.strength = [0.25,0.35,0.5,0.75,1]
    if custom { mix.proximityCurve = curve }
    project.bench.states = mix
    try project.encoded().write(to: source)
    _ = try Engine.run(["bake","--rules",source.path,"--profiles","--materials","none","--bpm","none",
                        "--breaths","none","--proximity","100,0,50,25,75","--library",output.path])
    let index = try JSONDecoder().decode(ProfileIndex.self, from: Data(contentsOf: output.appendingPathComponent("index.json")))
    #expect(index.entries.map(\.id) == ["proximity-000","proximity-025","proximity-050","proximity-075","proximity-100"])
    let clip = try Data(contentsOf: output.appendingPathComponent("proximity-000.wav"))

    // Send just the zero-closeness voice to the C host. With the custom
    // curve the right actuator should pulse twice in this quarter second.
    var director = hc_director()
    hc_init(&director, 789)
    #expect(hc_gain(&director, UInt32(HC_STATE), Float(mix.gain)) == 1)
    if custom { #expect(curve.apply(&director)) }
    let kind = UInt32(HC_PROXIMITY)
    #expect(hc_director_post_state(&director, kind, 0, 1, 0, 1) == 1)
    var raw = [Int8](repeating: 0, count: 750 * 2)
    raw.withUnsafeMutableBufferPointer { buffer in
        hc_render(&director, buffer.baseAddress, 735)
        #expect(hc_director_post_state(&director, kind, 0, 0, 0, 0) == 1)
        hc_render(&director, buffer.baseAddress! + 735 * 2, 15)
    }
    #expect(raw.contains { $0 != 0 } == custom)
    #expect(clip == Engine.actuatorClip(samples: raw))
}

@Test func profileParsingAndAtomicValidation() throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at:root) }
    let p = Project(), source = root.appendingPathComponent("Input.hapticrules")
    try p.encoded().write(to:source)
    let output = root.appendingPathComponent("Only")
    let prefix = ["bake","--rules",source.path,"--profiles"]
    let suffix = ["--library",output.path]
    for values in [["--bpm","0"],["--bpm","90,90"],["--seconds","nan"],["--materials","unknown"],
                   ["--proximity","-1"],["--proximity","0,0"],["--proximity","101"],
                   ["--breaths","4,"],["--seconds","4","--seconds","8"],
                   ["--materials","none","--bpm","none","--breaths","none","--proximity","none"]] {
        #expect(throws: StudioError.self) { try Engine.run(prefix+values+suffix) }
        #expect(!FileManager.default.fileExists(atPath:output.path))
    }
    let selected = ["--materials","wood,rubber","--bpm","140, 60","--breaths","none","--proximity","none","--seconds","0.5"]
    _ = try Engine.run(prefix+selected+suffix)
    let index = try JSONDecoder().decode(ProfileIndex.self,from:Data(contentsOf:output.appendingPathComponent("index.json")))
    #expect(index.entries.map(\.id) == ["press-0001","press-0002","heartbeat-060","heartbeat-140"])
    #expect(try Data(contentsOf:output.appendingPathComponent("heartbeat-140.wav")).count == 44+1500*4)
    var variant = p
    variant.bench.materials.append(.init(id:"../../escaped",name:"Custom"))
    var custom = ProfileBatch(variant)
    custom.materials = ["../../escaped"]
    custom.heartbeatBPM = []; custom.breathsPerMinute = []; custom.proximityPercent = []
    let safe = root.appendingPathComponent("Safe")
    try Engine.bakeProfiles(custom,from:variant,to:safe)
    #expect(try FileManager.default.contentsOfDirectory(atPath:safe.path).sorted() == ["index.json","press-0001.tactiletrigger"])
}

@Test func cancelledProfileBakeNeverPublishesAPartialLibrary() async throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at:root) }
    let project = Project()
    let batch = ProfileBatch(project)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try Engine.bakeProfiles(batch,from:project,to:root.appendingPathComponent("Cancelled"))
    }
    do {
        try await task.value
        Issue.record("Cancelled export published a library.")
    } catch is CancellationError {}
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
}

@Test func yieldClipsAreOptInDeterministicAndMatchTheSweep() throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at:root) }
    var p = Project()
    var press = PressAction(material:"wood")
    press.depthTableM = [0,2,7,16,29,49,75,106,141,180].map { $0/1e6 }
    press.yieldForceN = 450
    p.bench.press = press
    var batch = ProfileBatch(p)
    batch.heartbeatBPM = [90]; batch.breathsPerMinute = []; batch.proximityPercent = []
    #expect(!batch.yieldClips && batch.yieldMaterials(in:p).isEmpty)
    #expect(try Engine.bakeProfiles(batch,from:p,to:root.appendingPathComponent("static")) == 0)
    let staticFiles = try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("static").path)
    #expect(staticFiles.count == 8 && !staticFiles.contains { $0.hasPrefix("yield") })

    batch.yieldClips = true
    // Rubber never reaches 450 N over this travel and keeps only its static trigger.
    let breaking = batch.yieldMaterials(in:p)
    #expect(breaking == ["ceramic","steel","stone","wood"])
    for id in batch.materials {
        let action = ProfileBatch.press(id,in:p)
        #expect(try action.breaks(p.bench.materials) == (try action.sweep(p.bench.materials).fractures == 1))
    }
    #expect(try Engine.bakeProfiles(batch,from:p,to:root.appendingPathComponent("a")) == 4)
    batch.materials.reverse()
    #expect(try Engine.bakeProfiles(batch,from:p,to:root.appendingPathComponent("b")) == 4)
    let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
    let files = try FileManager.default.contentsOfDirectory(atPath:a.path).sorted()
    #expect(files.count == 16)
    for file in files {
        #expect(try Data(contentsOf:a.appendingPathComponent(file)) == Data(contentsOf:b.appendingPathComponent(file)))
    }
    // Every file of the static request is unchanged apart from the index.
    for file in staticFiles where file != "index.json" {
        #expect(try Data(contentsOf:a.appendingPathComponent(file))
                == Data(contentsOf:root.appendingPathComponent("static").appendingPathComponent(file)))
    }
    let index = try JSONDecoder().decode(ProfileIndex.self,from:Data(contentsOf:a.appendingPathComponent("index.json")))
    #expect(index.entries.map(\.id) == ["press-0001","yield-0001","press-0002","press-0003","yield-0003",
                                        "press-0004","yield-0004","press-0005","yield-0005","heartbeat-090"])
    var referenced = Set(["index.json"])
    for entry in index.entries {
        referenced.insert(entry.file)
        #expect(entry.file == entry.id+".tactile"+entry.kind)
        guard entry.id.hasPrefix("yield") else {
            if entry.kind == "pattern" { referenced.insert(entry.id+".wav") }
            continue
        }
        let material = try #require(entry.tags.last)
        #expect(entry.kind == "pattern" && entry.category == "mechanisms" && entry.tags.prefix(2) == ["press","yield"])
        let (sweep,drive) = try ProfileBatch.press(material,in:p).sweepDrive(p.bench.materials)
        let crack = try #require(sweep.events.first { $0.action == "fracture" })
        let off = try #require(sweep.events.first { $0.action == "off" })
        #expect(sweep.fractures == 1 && sweep.clicks == 1 && sweep.finalOff && off.milliseconds == crack.milliseconds+1)
        #expect(entry.summary.contains("at \(crack.milliseconds) ms") && entry.summary.contains("off at \(off.milliseconds) ms"))
        #expect(entry.summary.contains("6603 stereo frames") && entry.summary.contains("Finite"))
        let doc = try document(a.appendingPathComponent(entry.file))
        let tracks = try #require(doc["tracks"] as? [[String:Any]])
        let events = try #require(tracks.first?["events"] as? [[String:Any]])
        let clip = try #require(events.first?["clip"] as? [String:Any])
        #expect(doc["schemaVersion"] as? Int == 1 && tracks.count == 1 && events.count == 1)
        #expect(tracks[0]["id"] as? String == "press" && events[0]["type"] as? String == "audio")
        #expect(clip["path"] as? String == entry.id+".wav" && clip["trimEnd"] as? Double == 2.201)
        referenced.insert(entry.id+".wav")
        let wav = try Data(contentsOf:a.appendingPathComponent(entry.id+".wav"))
        #expect(wav.count == 44+6603*4 && wav == Engine.actuatorClip(samples:drive))
        // Silent until the yield instant, then the fracture and click, then silent at the end.
        let first = try #require(drive.firstIndex { $0 != 0 })
        #expect(first/2 >= crack.milliseconds*3 && first/2 < crack.milliseconds*3+6)
        #expect(drive.suffix(600).allSatisfy { $0 == 0 })
    }
    #expect(referenced == Set(files))

    // A holding press and a press without a yield force have nothing dynamic to export.
    var hold = p
    hold.bench.press?.onYield = .hold
    #expect(batch.yieldMaterials(in:hold).isEmpty)
    #expect(try Engine.bakeProfiles(batch,from:hold,to:root.appendingPathComponent("hold")) == 0)
    var none = p
    none.bench.press?.yieldForceN = nil
    #expect(batch.yieldMaterials(in:none).isEmpty && batch.yieldMaterials(in:Project()).isEmpty)

    let source = root.appendingPathComponent("Press.hapticrules")
    try p.encoded().write(to:source)
    let base = ["bake","--rules",source.path,"--profiles","--bpm","none","--breaths","none","--proximity","none"]
    let cli = root.appendingPathComponent("cli")
    #expect(try Engine.run(base+["--yield","clips","--library",cli.path])
            == "Baked 5 press profiles, 4 yield clips and 0 finite state patterns in \(cli.path).")
    #expect(try Data(contentsOf:cli.appendingPathComponent("yield-0005.wav")) == Data(contentsOf:a.appendingPathComponent("yield-0005.wav")))
    let plain = root.appendingPathComponent("plain")
    #expect(try Engine.run(base+["--yield","none","--library",plain.path])
            == "Baked 5 press profiles and 0 finite state patterns in \(plain.path).")
    #expect(try FileManager.default.contentsOfDirectory(atPath:plain.path).count == 6)
    #expect(throws: StudioError.self) { try Engine.run(base+["--yield","all","--library",root.appendingPathComponent("bad").path]) }
}
