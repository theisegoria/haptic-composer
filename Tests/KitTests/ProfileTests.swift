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

@Test func profileParsingAndAtomicValidation() throws {
    let root = try scratchProfiles()
    defer { try? FileManager.default.removeItem(at:root) }
    let p = Project(), source = root.appendingPathComponent("Input.hapticrules")
    try p.encoded().write(to:source)
    let output = root.appendingPathComponent("Only")
    let prefix = ["bake","--rules",source.path,"--profiles"]
    let suffix = ["--library",output.path]
    for values in [["--bpm","0"],["--bpm","90,90"],["--seconds","nan"],["--materials","unknown"],
                   ["--proximity","120"],["--breaths","4,"],["--seconds","4","--seconds","8"],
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
