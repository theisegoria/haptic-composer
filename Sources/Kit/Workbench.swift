import Foundation

public struct SurfacePreset: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var stiffness: Double
    public var loss: Double
    public var density: Double
    public var grainMM: Double
    public var modulusGPa: Double
    public var poisson: Double
    public var restitution: Double

    public init(id: String, name: String, stiffness: Double = 0.5, loss: Double = 0.3,
                density: Double = 800, grainMM: Double = 3, modulusGPa: Double = 10,
                poisson: Double = 0.3, restitution: Double = 0.5) {
        self.id = id; self.name = name; self.stiffness = stiffness; self.loss = loss
        self.density = density; self.grainMM = grainMM; self.modulusGPa = modulusGPa
        self.poisson = poisson; self.restitution = restitution
    }

    public var nominalHz: Double { 175 * sqrt(stiffness / 0.5) }
    public var decayMS: Double { max(3, 50 * (1-loss)) }
    public static let stock = [
        SurfacePreset(id: "steel", name: "Metal plate", stiffness: 1, loss: 0.08, density: 7850, grainMM: 0.4, modulusGPa: 200, poisson: 0.29, restitution: 0.60),
        SurfacePreset(id: "wood", name: "Hardwood", stiffness: 0.58, loss: 0.38, density: 720, grainMM: 3.2, modulusGPa: 12, poisson: 0.35),
        SurfacePreset(id: "rubber", name: "Rubber", stiffness: 0.14, loss: 0.85, density: 1100, grainMM: 6, modulusGPa: 0.005, poisson: 0.49, restitution: 0.8),
        SurfacePreset(id: "stone", name: "Stone", stiffness: 0.84, loss: 0.27, density: 2700, grainMM: 8, modulusGPa: 50, poisson: 0.25),
        SurfacePreset(id: "ceramic", name: "Ceramic", stiffness: 0.95, loss: 0.12, density: 2400, grainMM: 1.5, modulusGPa: 70, poisson: 0.2, restitution: 0.65)
    ]
}

public struct ContactRule: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var kind: String
    public var material: String?
    public var gain: Double
    public var pitch: Double
    public var damping: Double
    /// Optional condition. The rule then applies only to events carrying the same tag.
    public var tag: String?
    public init(id: String, kind: String, material: String? = nil, tag: String? = nil) {
        self.id = id; self.kind = kind; self.material = material; self.tag = tag
        gain = 1; pitch = 1; damping = 1
    }

    /// Tags compare exactly and are case-sensitive.
    public static func isTag(_ text: String) -> Bool {
        (1...64).contains(text.count) && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.contains(where: \.isNewline)
    }

    /// Editor text to a stored tag. Blank text means no condition.
    public static func tag(from text: String) -> String? {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }.prefix(64))
            .trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Material B conditions use the same identifiers as the event renderer. Event
/// definitions lack the mechanical fields required for a full surface preset.
public struct RuleMaterials: Sendable {
    /// Cache only the input-dependent part. Editing a rule or renaming a preset
    /// must not decode the sequence again, even when it contains 4,096 events.
    public struct EventIndex: Sendable {
        private struct Header: Decodable { let materials: [String: Material]? }
        fileprivate let input: Data?
        fileprivate let ids: [String]

        public init(_ input: Data? = nil) {
            self.input = input
            let header = input.flatMap { try? JSONDecoder().decode(Header.self, from: $0) }
            ids = header?.materials?.keys.sorted() ?? []
        }
    }

    public enum Target: Sendable, Equatable {
        case any
        case preset(SurfacePreset)
        case event(String)
        case unavailable(String)
    }

    public let ids: [String]
    private let targets: [String: Target]

    public init(_ project: Project, events: EventIndex) {
        var ids: [String] = []
        var targets: [String: Target] = [:]
        for preset in project.bench.materials + SurfacePreset.stock where targets[preset.id] == nil {
            ids.append(preset.id)
            targets[preset.id] = .preset(preset)
        }
        // Never offer another document's materials while the new index loads.
        if events.input == project.input {
            for id in events.ids where targets[id] == nil {
                ids.append(id)
                targets[id] = .event(id)
            }
        }
        self.ids = ids
        self.targets = targets
    }

    public subscript(id: String?) -> Target {
        guard let id else { return .any }
        return targets[id] ?? .unavailable(id)
    }
}

public struct Workbench: Codable, Sendable, Equatable {
    public var materials = SurfacePreset.stock
    public var rules = Contact.allCases.map { ContactRule(id: $0.rawValue, kind: $0.rawValue) }
    public var a = "steel"
    public var b = "wood"
    public var kind = "impact"
    public var stickSlip: Bool?
    public var speed = 0.55
    public var force = 5.0
    public var width = 1.0
    public var zones: [Double]?
    public var press: PressAction?
    public var states: StateMix?
    public var singleEvent = false
    /// Tag carried by the single bench contact, for trying a tagged rule.
    public var eventTag: String?
    public init() {}

    /// Most specific first: tag and material, tag, material, then catch-all rules.
    /// Rules of equal specificity keep their saved order.
    public var orderedRules: [ContactRule] {
        func rank(_ rule: ContactRule) -> Int { (rule.tag == nil ? 2 : 0) + (rule.material == nil ? 1 : 0) }
        return (0...3).flatMap { level in rules.filter { rank($0) == level } }
    }

    /// Readers without tag conditions would apply a tagged rule to every event, so tags need version 2.
    var formatVersion: Int {
        press == nil && states == nil && eventTag == nil && stickSlip != true && !rules.contains { $0.tag != nil } ? 1 : 2
    }

    func validate() throws {
        if let press { _ = try press.compile(materials) }
        try states?.validate()
        guard Set(materials.map(\.id)).count == materials.count,
              Set(rules.map(\.id)).count == rules.count,
              materials.contains(where: { $0.id == a }), materials.contains(where: { $0.id == b }),
              ["impact", "slide"].contains(kind), (0...20).contains(speed),
              (0...1000).contains(force), (0...1).contains(width) else { throw StudioError("Invalid bench settings.") }
        if let zones, zones.count != 10 || !zones.allSatisfy({ (1...8).contains($0) }) {
            throw StudioError("Expected ten dial positions with strengths from one to eight.")
        }
        for m in materials {
            guard !m.id.isEmpty, !m.name.isEmpty, (0.01...1).contains(m.stiffness),
                  (0...1).contains(m.loss), (1...30000).contains(m.density),
                  (0.1...100).contains(m.grainMM), (0.001...1000).contains(m.modulusGPa),
                  (0...0.499).contains(m.poisson), (0...1).contains(m.restitution) else {
                throw StudioError("Check the material fields for \(m.name).")
            }
        }
        guard eventTag.map(ContactRule.isTag) ?? true else { throw StudioError("Check the bench event tag.") }
        for r in rules {
            guard r.tag.map(ContactRule.isTag) ?? true else { throw StudioError("Check the tag on recipe \(r.kind).") }
            guard Contact(rawValue: r.kind) != nil, (0...2).contains(r.gain),
                  (0.2...3).contains(r.pitch), (0.2...3).contains(r.damping) else {
                throw StudioError("Check recipe \(r.kind).")
            }
        }
    }

    public static func presets(from data: Data) throws -> [SurfacePreset] {
        let rows: [SurfacePreset]
        do { rows = try JSONDecoder().decode([SurfacePreset].self,from:data) }
        catch DecodingError.keyNotFound(let key,let context) {
            let line = (context.codingPath.last?.intValue ?? 0)+1
            throw StudioError("Material \(line) is missing \(key.stringValue).")
        }
        guard !rows.isEmpty, Set(rows.map(\.id)).count == rows.count else {
            throw StudioError("Provide a nonempty JSON list with unique material IDs.")
        }
        var bench = Workbench()
        for row in rows {
            bench.materials.removeAll { $0.id == row.id }
            bench.materials.append(row)
        }
        try bench.validate()
        return rows
    }

    public func impact(mass: Double, height: Double) -> (impulse: Double, milliseconds: Double) {
        guard let first = materials.first(where: { $0.id == a }),
              let second = materials.first(where: { $0.id == b }), height > 0, mass > 0 else { return (0,0) }
        let velocity = sqrt(2 * 9.80665 * height)
        let impulse = (1 + min(first.restitution, second.restitution)) * mass * velocity
        func compliance(_ m: SurfacePreset) -> Double { (1 - m.poisson*m.poisson) / (m.modulusGPa * 1e9) }
        let elastic = 1 / (compliance(first) + compliance(second))
        let radius = pow(3 * mass / (4 * Double.pi * first.density), 1.0/3.0)
        let t = 2.87 * pow((mass/elastic) * (mass/elastic) / (radius * velocity), 0.2)
        return (impulse, min(100,max(0.001,t*1000)))
    }
}

public extension Project {
    var bench: Workbench {
        get { workbench ?? Workbench() }
        set {
            version = newValue.formatVersion
            workbench = newValue
        }
    }

    var wantedZones: [Double] {
        if let zones = bench.zones, zones.count == 10 { return zones }
        let n = max(1,min(8,self["detent"].rounded()))
        return [1,1,max(1,floor(n/2)),n,1,1,max(1,floor(n/2)),n,1,1]
    }
}

public struct BenchPlot: Sendable {
    public enum Channel: Int, Sendable { case left, right }
    public let channel: Channel
    public let leftPeak, rightPeak: Float
    public let start: Double
    public let seconds: Double
    public let signal: [Float]
    public let steps: [Float]
    public let spectrum: [Float]
    public let carrier: Double
    public let decayMS: Double
    public let peak: Double
    public let peakMS: Double
    public let simultaneous: Int

    init(bake: Bake, progress: Double, channel requested: Channel? = nil) {
        let window = min(bake.frames, 120)
        let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
        let frame = min(bake.frames-1,Int(fraction*Double(bake.frames)))
        let first = min(bake.frames-window,max(0, frame-window/4))
        start = Double(first)/3000
        seconds = Double(window)/3000
        let recipe = bake.recipes.last { $0.start <= frame } ?? bake.recipes[0]
        carrier = recipe.hz
        decayMS = recipe.decay*1000
        simultaneous = bake.peakVoices
        // A newly triggered contact can be muted or much quieter than an
        // overlapping voice. Inspect the actual mix before quantization.
        var left: Float = 0, right: Float = 0
        for i in first..<(first + window) {
            left = max(left, abs(bake.scope[2*i]))
            right = max(right, abs(bake.scope[2*i+1]))
        }
        leftPeak = left
        rightPeak = right
        channel = requested ?? (right > left ? .right : .left)
        let side = channel.rawValue
        let raw = (first..<(first+window)).map { bake.scope[$0*2+side] }
        signal = raw
        steps = (first..<(first+window)).map { Float(bake.samples[$0*2+side])/127 }
        let top = raw.indices.max { abs(raw[$0]) < abs(raw[$1]) } ?? 0
        peak = Double(abs(raw[top]))
        peakMS = Double(first+top)/3
        let count = min(384,bake.frames)
        let base = min(bake.frames-count,max(0,frame-count/4))
        let hann = count == 384 ? Self.fullWindow : Self.window(count)
        let values = (0..<count).map { Double(bake.scope[(base+$0)*2+side]) * hann[$0] }
        spectrum = Self.magnitudes(values)
    }

    private static let fullWindow = window(384)
    private static func window(_ count: Int) -> [Double] {
        (0..<count).map { 0.5 - 0.5*cos(2 * .pi * Double($0)/Double(count-1)) }
    }

    // The display has a fixed 384-sample frequency grid, including short
    // contacts. Advance independent Goertzel bins together, keeping Double
    // precision and the same Hann normalization for every contact duration.
    private static let coefficients: [SIMD4<Double>] = stride(from: 0, through: 96, by: 4).map { first in
        func coefficient(_ bin: Int) -> Double { 2*cos(2 * Double.pi * Double(bin)/384) }
        return SIMD4(coefficient(first), coefficient(first+1), coefficient(first+2), coefficient(first+3))
    }

    private static func magnitudes(_ values: [Double]) -> [Float] {
        var result = [Float]()
        result.reserveCapacity(97)
        for coeff in coefficients {
            var a = SIMD4<Double>.zero, b = SIMD4<Double>.zero
            for value in values {
                let next = value + coeff*a - b
                b = a
                a = next
            }
            let power = a*a + b*b - coeff*a*b
            for i in 0..<min(4, 97-result.count) {
                result.append(Float(sqrt(max(0, power[i]))*4/Double(values.count)))
            }
        }
        return result
    }
}
