import Foundation
import HapticRuntime

public enum Contact: String, Codable, CaseIterable, Sendable {
    case impact, slide, roll, fracture, detent
    var bus: UInt32 { UInt32(Self.allCases.firstIndex(of: self)!) }
}

struct Material: Codable {
    let stiffness: Double
    let loss: Double
    let grainMM: Double

    static let stock: [String: Material] = [
        "steel": Material(stiffness: 1, loss: 0.08, grainMM: 0.4),
        "wood": Material(stiffness: 0.58, loss: 0.38, grainMM: 3.2),
        "rubber": Material(stiffness: 0.14, loss: 0.85, grainMM: 6),
        "stone": Material(stiffness: 0.84, loss: 0.27, grainMM: 8),
        "ceramic": Material(stiffness: 0.95, loss: 0.12, grainMM: 1.5)
    ]
}

public struct Event: Codable, Sendable, Equatable {
    public var kind: Contact
    public var time: Double
    public var materialA: String?
    public var materialB: String?
    public var massKg: Double?
    public var dropM: Double?
    public var speedMps: Double?
    public var duration: Double?
    public var pan: Double?
    public var gain: Double?
    /// Optional host label. Rules with a tag condition match it exactly.
    public var tag: String?
    public var stickSlip: Bool?
}

struct Bench: Codable {
    let schemaVersion: Int
    var materials: [String: Material]?
    var busGains: [String: Double]?
    let events: [Event]

    static func read(_ data: Data) throws -> Bench {
        do { return try JSONDecoder().decode(Self.self, from: data) }
        catch let error as DecodingError {
            let keys: [any CodingKey]
            switch error {
            case .keyNotFound(let key, let context): keys = context.codingPath + [key]
            case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
                keys = context.codingPath
            @unknown default: keys = []
            }
            guard !keys.isEmpty else { throw StudioError("Expected a contact bench JSON object.") }
            let path = keys.map { key in key.intValue.map { "[\($0)]" } ?? "." + key.stringValue }.joined()
            throw StudioError("Missing or invalid field \(path.dropFirst()).")
        }
    }

    static let demo = Bench(schemaVersion: 1, events: [
        Event(kind: .impact, time: 0),
        Event(kind: .impact, time: 0.21, materialB: "stone", dropM: 0.28),
        Event(kind: .roll, time: 0.36, materialB: "wood", speedMps: 0.31, duration: 0.48),
        Event(kind: .slide, time: 0.67, materialB: "rubber", speedMps: 0.62, duration: 0.24),
        Event(kind: .detent, time: 0.97),
        Event(kind: .fracture, time: 1.13, materialA: "ceramic", materialB: "stone")
    ])

    mutating func includeMaterials(from settings: Workbench) {
        var library = materials ?? [:]
        for material in settings.materials where library[material.id] == nil {
            library[material.id] = Material(stiffness: material.stiffness, loss: material.loss, grainMM: material.grainMM)
        }
        materials = library
    }

    func validate() throws {
        guard schemaVersion == 1, (1...4096).contains(events.count) else {
            throw StudioError("Expected a version 1 bench with 1 to 4,096 events.")
        }
        for (name, m) in materials ?? [:] {
            guard !name.isEmpty, (0.01...1).contains(m.stiffness), (0...1).contains(m.loss),
                  (0.1...100).contains(m.grainMM) else { throw StudioError("Invalid material \(name).") }
        }
        for (index,event) in events.enumerated() {
            guard event.stickSlip != true || event.kind == .slide else {
                throw StudioError("events[\(index)].stickSlip requires a slide event.")
            }
            guard event.tag.map(ContactRule.isTag) ?? true else {
                throw StudioError("events[\(index)].tag needs 1 to 64 characters without surrounding spaces.")
            }
        }
        for (kind, level) in busGains ?? [:] {
            guard Contact(rawValue: kind) != nil, (0...2).contains(level) else {
                throw StudioError("Unknown bus or gain outside 0–2 for \(kind).")
            }
        }
    }
}

/// A sequence or bake uses one immutable snapshot of the settings. Index the
/// first saved rule for each condition once, including any wildcard fields.
struct RecipeContext: Sendable {
    private struct Condition: Hashable, Sendable {
        let kind: String
        let material, tag: String?
    }
    let project: Project
    let source: Bench
    let settings: Workbench
    private let first: [Condition: Int]

    init(_ project: Project, source: Bench) throws {
        let settings = project.bench
        var entries: [Condition: Int] = [:]
        for (index, rule) in settings.rules.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let key = Condition(kind: rule.kind, material: rule.material, tag: rule.tag)
            if entries[key] == nil { entries[key] = index }
        }
        self.project = project
        self.source = source
        self.settings = settings
        first = entries
    }

    func rule(for event: Event) -> ContactRule? {
        let kind = event.kind.rawValue, material = event.materialB ?? "wood"
        func match(_ material: String?, _ tag: String?) -> ContactRule? {
            guard let index = first[Condition(kind: kind, material: material, tag: tag)] else { return nil }
            return settings.rules[index]
        }
        // Mirror the inspector's Workbench.orderedRules specificity order.
        if let tag = event.tag, let tagged = match(material, tag) ?? match(nil, tag) { return tagged }
        return match(material, nil) ?? match(nil, nil)
    }
}

struct Recipe {
    let kind: Contact
    let voice: UInt32
    let start: Int
    let duration: Double
    let hz: Double
    let decay: Double
    let level: Double
    let pan: Double
    let grains: Double

    // hc_fire uses lroundf on the duration independently of the start frame.
    static func durationFrames(_ seconds: Double) -> Int {
        Int((Float(seconds) * Float(HC_RATE)).rounded())
    }

    var endFrame: Int { start + Self.durationFrames(duration) }

    init(_ event: Event, in context: RecipeContext) throws {
        func material(_ name: String) throws -> Material {
            guard let value = context.source.materials?[name] ?? Material.stock[name] else {
                throw StudioError("Unknown material \(name). Add a definition in materials.")
            }
            return value
        }
        let project = context.project, bench = context.settings
        let rule = context.rule(for: event)
        let a = try material(event.materialA ?? "steel")
        let b = try material(event.materialB ?? "wood")
        let mass = event.massKg ?? project["mass"]
        let height = event.dropM ?? project["height"]
        let speed = event.speedMps ?? 0.55
        let gain = event.gain ?? 1
        guard (0...60).contains(event.time), (0.001...1000).contains(mass),
              (0...100).contains(height), (0...100).contains(speed),
              (0...2).contains(gain), (-1...1).contains(event.pan ?? 0) else {
            throw StudioError("Invalid physical descriptor on \(event.kind.rawValue) at \(event.time) s.")
        }
        kind = event.kind
        voice = event.stickSlip == true ? UInt32(HC_STICK_SLIP) : event.kind.bus
        start = Int((event.time * 3000).rounded())
        let stiffness = 2 * a.stiffness * b.stiffness / (a.stiffness + b.stiffness)
        let loss = (a.loss + b.loss) * 0.5
        hz = min(450, max(35, 175 * sqrt(stiffness * project["stiffness"] / mass) * (rule?.pitch ?? 1)))
        let transient = kind == .impact || kind == .fracture || kind == .detent
        let velocity = transient ? sqrt(2 * 9.80665 * height) : speed
        let impulse: Double
        if bench.singleEvent {
            impulse = transient ? bench.impact(mass: mass, height: height).impulse : bench.force * speed * 0.2
        } else { impulse = mass * velocity * (transient ? 1 : 4) }
        let drive = pow(impulse / (1 + impulse), project["gamma"])
        level = min(1, drive * gain * project["gain"] * (rule?.gain ?? 1))
        pan = min(1, max(-1, (event.pan ?? 0) * bench.width + project["pan"] * bench.width))
        decay = kind == .detent ? 0.006 : max(0.003, 0.05 * (1 - loss) / project["damping"] / (rule?.damping ?? 1))
        switch kind {
        case .impact, .detent: duration = event.duration ?? decay * 5
        case .fracture: duration = event.duration ?? decay * 7
        case .slide, .roll: duration = event.duration ?? 0.45
        }
        guard (0.005...60).contains(duration), event.time + duration <= 60 else {
            throw StudioError("Use durations of at least 5 ms. The bench spans up to 60 seconds.")
        }
        guard start + Self.durationFrames(duration) <= 60 * Int(HC_RATE) else {
            throw StudioError("This contact ends past 60 seconds on the 3 kHz grid. Move it one frame earlier.")
        }
        let spacing = (a.grainMM + b.grainMM) / 2000
        let contacts = speed / spacing * (kind == .roll ? 0.25 : 1)
        grains = min(500, max(1, kind == .fracture ? 30 + 170 * drive : contacts))
    }
}

struct Bake {
    let samples: [Int8]
    let scope: [Float]
    let recipes: [Recipe]
    let peakVoices: Int
    let stolen: Int
    let events: [hc_timed_event]
    let queuePeak: Int
    let queueFlushes: Int
    let gains: [String: Double]
    var frames: Int { samples.count / 2 }

    init(_ project: Project, isolatedState: StateVoice? = nil, blockFrames: Int = Int(HC_REPORT_FRAMES)) throws {
        try Task.checkCancellation()
        guard (1...4096).contains(blockFrames) else { throw StudioError("Choose a block size from 1 to 4,096 frames.") }
        for c in Engine.controls where !c.range.contains(project[c.key]) {
            throw StudioError("Out of range: \(c.title)")
        }
        let settings = project.bench
        try settings.validate()
        var source: Bench
        if isolatedState != nil {
            guard settings.states != nil else { throw StudioError("Choose a state to sample.") }
            // No contact input, implicit demo, impact ducking or one-shot voices.
            source = Bench(schemaVersion: 1, events: [])
        } else if settings.singleEvent {
            source = Bench(schemaVersion: 1, events: [Event(kind: settings.kind == "impact" ? .impact : .slide,
                time: 0, materialA: settings.a, materialB: settings.b, speedMps: settings.speed, tag: settings.eventTag,
                stickSlip: settings.kind == "slide" ? settings.stickSlip : nil)])
        } else {
            source = try project.input.map(Bench.read) ?? Bench.demo
        }
        source.includeMaterials(from: settings)
        if isolatedState == nil { try source.validate() }
        let context = try RecipeContext(project, source: source)
        let ordered = try source.events.enumerated().map { index, event in
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            do { return try Recipe(event, in: context) }
            catch let error as StudioError { throw StudioError("events[\(index)]: \(error.message)") }
        }.sorted { $0.start < $1.start }
        recipes = ordered
        let contactEnd = ordered.lazy.map(\.endFrame).max() ?? 0
        let stateEnd = Int(((settings.states?.duration ?? 0) * 3000).rounded())
        let count = max(contactEnd, stateEnd)
        var director = hc_director()
        hc_init(&director, 789)
        try settings.states?.configure(&director, master: project["gain"])
        let carrier = Float(settings.states?.carrierHz ?? StateMix.defaultCarrierHz)
        let gap = settings.states?.gapFraction ?? StateMix.defaultGap
        gains = source.busGains ?? [:]
        for bus in Contact.allCases {
            _ = hc_gain(&director, bus.bus, Float(gains[bus.rawValue] ?? 1))
        }
        // State startup precedes frame-zero contacts. At the release frame,
        // preserve the original contact order before ending all three states.
        var schedule = settings.states?.events(at: 0, only: isolatedState, releasing: false) ?? []
        for r in ordered {
            var entry = hc_timed_event()
            entry.frame = UInt32(r.start)
            entry.event.type = UInt32(HC_EVENT_CONTACT)
            entry.event.contact = hc_contact_event(kind: r.voice, frequency: Float(r.hz), decay: Float(r.decay),
                level: Float(r.level), pan: Float(r.pan), duration: Float(r.duration), grains: Float(r.grains))
            schedule.append(entry)
        }
        if let states = settings.states {
            let release = stateEnd - Int(HC_RELEASE_FRAMES)
            let index = schedule.firstIndex { Int($0.frame) > release } ?? schedule.endIndex
            schedule.insert(contentsOf: states.events(at: release, only: isolatedState, releasing: true), at: index)
        }
        events = schedule
        var output = Array(repeating: Int8(0), count: count * 2)
        var trace = Array(repeating: Float(0), count: count * 2)
        queueFlushes = try schedule.withUnsafeBufferPointer { entries in
            var line = hc_timeline()
            guard hc_timeline_init(&line, entries.baseAddress, UInt32(entries.count), UInt32(count), carrier, gap) == 1 else {
                throw StudioError("The director rejected an event or heartbeat setting.")
            }
            try trace.withUnsafeMutableBufferPointer { scope in
                try output.withUnsafeMutableBufferPointer { buffer in
                    // Keep cancellation responsive even with long renders, without
                    // checking every sample when a timing review uses tiny blocks.
                    var nextCheck = 0
                    while Int(line.cursor) < count {
                        let frame = Int(line.cursor)
                        if frame >= nextCheck {
                            try Task.checkCancellation()
                            nextCheck = frame + 1024
                        }
                        let n = min(count - frame, blockFrames)
                        guard hc_timeline_render(&line, &director, buffer.baseAddress! + 2 * frame,
                                                 scope.baseAddress! + 2 * frame, UInt32(n)) == 1 else {
                            throw StudioError("The director rejected the event schedule.")
                        }
                    }
                }
            }
            try Task.checkCancellation()
            guard line.next == line.count, director.stateDrops == 0, director.contactDrops == 0 else {
                throw StudioError("The director did not deliver every event.")
            }
            return Int(line.flushes)
        }
        queuePeak = Int(director.queuePeak)
        scope = trace
        samples = output
        peakVoices = Int(director.peakVoices)
        stolen = Int(director.stolen)
    }
}

public enum Engine {
    public static let controls = [
        Control("mass", "Mass (kg)", 0.05...5, 0.5, 0.05),
        Control("height", "Drop height (m)", 0...3, 0.8, 0.01),
        Control("stiffness", "Stiffness scale", 0.1...3, 1),
        Control("damping", "Damping scale", 0.25...3, 1),
        Control("gamma", "Response exponent", 0.2...2, 0.6),
        Control("pan", "Stereo pan", -1...1, -0.24),
        Control("gain", "Master gain", 0...2, 1),
        Control("detent", "Dial resistance", 1...8, 6, 1)
    ]
    public static let modes = ["Actuators", "Spectrum", "Detents"]
    public static let inputExtensions = ["json"]
    public static let outputExtension = "tactilepattern"
    public static let help = """
      bake --rules <project.hapticrules> --events <file or folder> --library <new folder>
      bake --rules <project.hapticrules> --profiles [--materials steel,wood] [--bpm 60,90,140]
           [--breaths 12,18,30] [--proximity 25,50,100] [--seconds 4] [--yield clips|none] --library <new folder>
      Use none to omit a profile group. Proximity is an integer percent.
      --yield clips adds a finite fracture and click clip for each material whose press breaks.
      render <project.hapticrules> [--events <file.json>] --out <stereo.s8>
      timing <project.hapticrules> [--events <file.json>] [--block-frames <1…4096>] [--json]
      events export <project.hapticrules> --out <new.json>
      events import <project.hapticrules> <events.json> --out <new.hapticrules> [--keep-history]
      events stagger <project.hapticrules> --event <zero-based index> --out <new.hapticrules> [--keep-history]
      Import and stagger omit private undo data unless you request --keep-history.
      events plan <project.hapticrules> --max-delay-ms <0…60000> [--block-frames <1…4096>] [--json] [--out <new.hapticrules>]
      trigger <project.hapticrules> --out <dial.tactiletrigger>
      press <project.hapticrules> [--material <id>] [--step-um <value> | --depths-um <ten comma-separated values>]
           [--full-force-n <force>] [--yield-n <force or 0 to disable>] [--on-yield break|hold]
           [--click-level <0.01–1>] [--out <new.hapticrules>]
      press-sweep <project.hapticrules> [same press options except --out]
      The sweep uses an offline 1 kHz host with no controller connection.
      states [<project.hapticrules>] [--carrier-hz <40–60>] [--gap-fraction <0.15–0.35>]
           [--proximity-rates <five pulses per second>]
           [--proximity-strengths <five values in 0–1>] [--proximity-curve fixed] --out <new.hapticrules>
      Proximity tables apply at 0, 25, 50, 75 and 100 percent closeness and never decrease.
      Press and states retain existing undo data. Use history extract before sharing.
      calibrate start <project.hapticrules> [--material <id>] [--seed <u32>] [--repetitions 2|4|6|8]
           [--operator --model <controller>] --out <new session folder>
      calibrate status <session>
      calibrate pair <session>
      calibrate answer <session> --trial <number> --choice A|B|tie|skip [--felt-both]
      calibrate answer <session> --from-file <answer.json from Haptic Preview>
      calibrate finish <session> --out <new report folder>
      calibrate review <session> --rules <project.hapticrules>
      calibrate apply <session> --rules <project.hapticrules> --axes <comma-separated choices> --out <new.hapticrules>
      Choices: materialForce, yieldClick, heartbeatCarrier, pulseGap. Only eligible operator preferences apply.
      Calibration defaults to rehearsal. Commands only create local files and never drive a controller.
    Import a version 1 events JSON file or use the built-in material bench.
    """
    static func resistance(_ project: Project) -> [Int] {
        project.wantedZones.map { Int(min(8,max(1,$0.rounded()))) }
    }
}
