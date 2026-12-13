import Foundation

/// Offline library request. State groups are independent lists, never a Cartesian product.
public struct ProfileBatch: Sendable, Equatable {
    public var materials: [String]
    public var heartbeatBPM: [Int]
    public var breathsPerMinute: [Int]
    public var proximityPercent: [Int]
    public var seconds: Double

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
        for (values,range) in [(heartbeatBPM,30...220),(breathsPerMinute,4...60),(proximityPercent,1...100)] {
            guard values.allSatisfy(range.contains), Set(values).count == values.count else {
                throw StudioError("Use distinct profile values in \(range.lowerBound)–\(range.upperBound).")
            }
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
    public static func bakeProfiles(_ request: ProfileBatch, from project: Project, to output: URL) throws {
        try request.validate(for: project)
        let materials = Dictionary(uniqueKeysWithValues:project.bench.materials.map { ($0.id,$0) })
        try stageLibrary(name: project.name, output: output) { folder in
            var entries = [[String:Any]]()
            for (i,material) in request.materials.sorted().enumerated() {
                try Task.checkCancellation()
                guard let surface = materials[material] else { throw StudioError("Unknown material \(material).") }
                var p = project
                var action = p.bench.press ?? PressAction(material:material)
                action.material = material
                p.bench.press = action
                // User-defined material IDs never become paths.
                let id = String(format:"press-%04d",i+1)
                let filename = id + ".tactiletrigger"
                let title = "Press · " + surface.name
                try trigger(p,title:title).write(to:folder.appendingPathComponent(filename))
                entries.append(["id":id,"kind":"trigger","file":filename,"category":"mechanisms",
                                "title":title,"tags":["press",material],
                                "summary":"Static ten-zone resistance. Uncalibrated."])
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
                let bake = try Bake(p, isolatedState:voice)
                let id = voice.rawValue + "-" + String(format:"%03d",rate)
                let filename = id + ".tactilepattern"
                let clip = id + ".wav"
                try actuatorClip(bake).write(to:folder.appendingPathComponent(clip))
                try pattern(bake,name:title,clip:clip,state:true).write(to:folder.appendingPathComponent(filename))
                entries.append(["id":id,"kind":"pattern","file":filename,"category":"states",
                                "title":title,"tags":["state",voice.rawValue],
                                "summary":"Finite clip, \(bake.frames) stereo frames at 3 kHz. No loop."])
            }
            return entries
        }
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
            case "--bpm": batch.heartbeatBPM = try ProfileBatch.rates(value,range:30...220)
            case "--breaths": batch.breathsPerMinute = try ProfileBatch.rates(value,range:4...60)
            case "--proximity": batch.proximityPercent = try ProfileBatch.rates(value,range:1...100)
            case "--seconds":
                guard let t = Double(value) else { throw StudioError(help) }
                batch.seconds = t
            default: throw StudioError(help)
            }
        }
        try bakeProfiles(batch,from:project,to:URL(fileURLWithPath:destination))
        return "Baked \(batch.materials.count) press profiles and \(batch.patternCount) finite state patterns in \(destination)."
    }
}
