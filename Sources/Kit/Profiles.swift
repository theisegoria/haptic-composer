import Foundation

/// Offline library request. State groups are independent lists, never a Cartesian product.
public struct ProfileBatch: Sendable, Equatable {
    public static let heartbeatRange = 30...220
    public static let breathingRange = 4...60
    /// Zero selects the first curve point, which can have nonzero strength.
    public static let proximityRange = 0...100

    public var materials: [String]
    public var heartbeatBPM: [Int]
    public var breathsPerMinute: [Int]
    public var proximityPercent: [Int]
    public var seconds: Double
    /// Adds one finite yield clip for each selected material whose press breaks. Off by default.
    public var yieldClips = false

    public init(_ project: Project) {
        materials = project.bench.materials.map(\.id)
        heartbeatBPM = [60,90,140]
        breathsPerMinute = [12,18,30]
        proximityPercent = [25,50,100]
        seconds = project.bench.states?.duration ?? 4
    }

    public var patternCount: Int { heartbeatBPM.count + breathsPerMinute.count + proximityPercent.count }

    /// Shared by the CLI and sheet. Empty text or "none" disables one group.
    public static func rates(_ input: String, range: ClosedRange<Int>) throws -> [Int] {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text == "none" { return [] }
        let list = try text.split(separator:",",omittingEmptySubsequences:false).map { part in
            guard let n = Int(part.trimmingCharacters(in:.whitespaces)), range.contains(n) else {
                throw StudioError("Use comma-separated integers in \(range.lowerBound)–\(range.upperBound).")
            }
            return n
        }
        guard Set(list).count == list.count else { throw StudioError("Remove duplicate profile values.") }
        return list.sorted()
    }

    func validate(for project: Project) throws {
        try project.bench.validate()
        guard !materials.isEmpty || patternCount > 0 else { throw StudioError("Choose at least one profile.") }
        guard (0.1...60).contains(seconds) else { throw StudioError("Choose a duration from 0.1 to 60 seconds.") }
        guard Set(materials).count == materials.count else { throw StudioError("Remove duplicate materials.") }
        let available = Set(project.bench.materials.map(\.id))
        for id in materials where !available.contains(id) { throw StudioError("Unknown material \(id).") }
        for (values,range) in [(heartbeatBPM, Self.heartbeatRange), (breathsPerMinute, Self.breathingRange),
                               (proximityPercent, Self.proximityRange)] {
            guard values.allSatisfy(range.contains), Set(values).count == values.count else {
                throw StudioError("Use distinct profile values in \(range.lowerBound)–\(range.upperBound).")
            }
        }
    }

    /// The press each material entry uses: the project's settings with that material.
    static func press(_ material: String, in project: Project) -> PressAction {
        var action = project.bench.press ?? PressAction(material:material)
        action.material = material
        return action
    }

    /// Selected materials that receive a yield clip, in export order.
    public func yieldMaterials(in project: Project) -> [String] {
        guard yieldClips else { return [] }
        return materials.sorted().filter {
            (try? Self.press($0,in:project).breaks(project.bench.materials)) ?? false
        }
    }

    var voices: [(StateVoice,Int)] {
        heartbeatBPM.sorted().map { (.heartbeat,$0) } +
        breathsPerMinute.sorted().map { (.breathing,$0) } +
        proximityPercent.sorted().map { (.proximity,$0) }
    }
}

extension Engine {
    /// Writes one self-contained Tactile schema 1 library. No input contact data
    /// is read, and no device connection or controller transport is involved.
    /// Returns the number of yield clips written.
    @discardableResult
    public static func bakeProfiles(_ request: ProfileBatch, from project: Project, to output: URL) throws -> Int {
        try request.validate(for: project)
        let materials = Dictionary(uniqueKeysWithValues:project.bench.materials.map { ($0.id,$0) })
        var yields = 0
        try stageLibrary(name: project.name, output: output) { folder in
            var entries = [[String:Any]]()
            for (i,material) in request.materials.sorted().enumerated() {
                try Task.checkCancellation()
                guard let surface = materials[material] else { throw StudioError("Unknown material \(material).") }
                var p = project
                let action = ProfileBatch.press(material,in:project)
                p.bench.press = action
                // User-defined material IDs never become paths.
                let id = String(format:"press-%04d",i+1)
                let filename = id + ".tactiletrigger"
                let title = "Press · " + surface.name
                try trigger(p,title:title).write(to:folder.appendingPathComponent(filename))
                entries.append(["id":id,"kind":"trigger","file":filename,"category":"mechanisms",
                                "title":title,"tags":["press",material],
                                "summary":"Static ten-zone resistance. Uncalibrated."])
                guard request.yieldClips, try action.breaks(project.bench.materials) else { continue }
                // The reference sweep presses for one second. Its drive holds the fracture and click.
                let (sweep,drive) = try action.sweepDrive(project.bench.materials)
                guard sweep.fractures == 1, sweep.clicks == 1,
                      let crack = sweep.events.first(where: { $0.action == "fracture" }),
                      let off = sweep.events.first(where: { $0.action == "off" && $0.milliseconds >= crack.milliseconds })
                else { throw StudioError("The yield sweep for \(surface.name) did not break once.") }
                let clipID = String(format:"yield-%04d",i+1)
                let clip = clipID + ".wav", pattern = clipID + ".tactilepattern"
                let name = "Yield · " + surface.name
                try actuatorClip(samples:drive).write(to:folder.appendingPathComponent(clip))
                try clipPattern(frames:drive.count/2,name:name,clip:clip,track:("press","Press"))
                    .write(to:folder.appendingPathComponent(pattern))
                entries.append(["id":clipID,"kind":"pattern","file":pattern,"category":"mechanisms",
                                "title":name,"tags":["press","yield",material],
                                "summary":"Finite clip, \(drive.count/2) stereo frames at 3 kHz. Fracture and click at "
                                    + "\(crack.milliseconds) ms of a one-second press, trigger off at \(off.milliseconds) ms. "
                                    + "No loop. Uncalibrated."])
                yields += 1
            }
            for (voice,rate) in request.voices {
                try Task.checkCancellation()
                var p = project
                var mix = p.bench.states ?? StateMix()
                mix.duration = request.seconds
                let title: String
                switch voice {
                case .heartbeat:
                    mix.bpm = Double(rate)
                    title = "Heartbeat · \(rate) bpm"
                case .breathing:
                    mix.breaths = Double(rate)
                    title = "Breathing · \(rate)/min"
                case .proximity:
                    mix.closeness = Double(rate)/100
                    title = "Proximity · \(rate)%"
                }
                p.bench.states = mix
                // The fixed mapping keeps its earlier summary text.
                let note = voice == .proximity && mix.proximityCurve != nil ? " Custom proximity curve." : ""
                let bake = try Bake(p, isolatedState:voice)
                let id = voice.rawValue + "-" + String(format:"%03d",rate)
                let filename = id + ".tactilepattern"
                let clip = id + ".wav"
                try actuatorClip(bake).write(to:folder.appendingPathComponent(clip))
                try pattern(bake,name:title,clip:clip,state:true).write(to:folder.appendingPathComponent(filename))
                entries.append(["id":id,"kind":"pattern","file":filename,"category":"states",
                                "title":title,"tags":["state",voice.rawValue],
                                "summary":"Finite clip, \(bake.frames) stereo frames at 3 kHz. No loop." + note])
            }
            return entries
        }
        return yields
    }

    static func profileCommand(_ args: [String]) throws -> String {
        guard args.count >= 6, args.count.isMultiple(of:2), args[1] == "--rules",
              args[args.count-2] == "--library", let destination = args.last, !destination.isEmpty else {
            throw StudioError(help)
        }
        let project = try Project.read(Data(contentsOf:URL(fileURLWithPath:args[2])))
        var batch = ProfileBatch(project)
        var seen = Set<String>()
        for i in stride(from:4,to:args.count-2,by:2) {
            let value = args[i+1]
            guard seen.insert(args[i]).inserted, !value.isEmpty else { throw StudioError(help) }
            switch args[i] {
            case "--materials":
                batch.materials = value == "none" ? [] : value.split(separator:",",omittingEmptySubsequences:false)
                    .map { $0.trimmingCharacters(in:.whitespaces) }
            case "--bpm": batch.heartbeatBPM = try ProfileBatch.rates(value, range: ProfileBatch.heartbeatRange)
            case "--breaths": batch.breathsPerMinute = try ProfileBatch.rates(value, range: ProfileBatch.breathingRange)
            case "--proximity": batch.proximityPercent = try ProfileBatch.rates(value, range: ProfileBatch.proximityRange)
            case "--seconds":
                guard let t = Double(value) else { throw StudioError(help) }
                batch.seconds = t
            case "--yield":
                guard ["clips","none"].contains(value) else { throw StudioError(help) }
                batch.yieldClips = value == "clips"
            default: throw StudioError(help)
            }
        }
        let yields = try bakeProfiles(batch,from:project,to:URL(fileURLWithPath:destination))
        let clips = batch.yieldClips ? ", \(yields) yield clips" : ""
        return "Baked \(batch.materials.count) press profiles\(clips) and \(batch.patternCount) finite state patterns in \(destination)."
    }
}
