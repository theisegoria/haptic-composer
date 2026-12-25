import Foundation
import Darwin

/// Read the authoring file once. An edit must use the same verified cursor
/// for the visible project and for the history carried into its copy.
struct RulesEdit {
    let project: Project
    private let original: Data
    private let history: HistoryTimeline

    init(_ source: URL) throws {
        original = try Data(contentsOf: source)
        history = try HistoryTimeline(data: original, tool: Studio.cli)
        project = try Project.read(history.current)
    }

    func encoded(_ updated: Project, op: String, keepHistory: Bool) throws -> Data {
        // Sharing copies omit the archive even when nothing changed.
        guard keepHistory else { return try updated.encoded() }
        // Reformatting legacy JSON alone must not discard a pending redo.
        guard updated != project else { return original }
        let bytes = try updated.encoded()
        guard history.enrolled else { return bytes }
        var copy = history
        try copy.record(bytes, op: op)
        return try copy.encoded()
    }
}

/// A replacement is valid only for the file that was selected, and only
/// while it stays independent of the project, event source and undo history.
private struct ExportFile: Equatable {
    let device: dev_t
    let inode: ino_t
    let seconds, nanoseconds: Int

    init?(at url: URL, project: URL?, events: URL?, history: HistoryTimeline?) throws {
        guard url.pathExtension.lowercased() != Studio.projectExtension else {
            throw StudioError("Choose a destination separate from project files.")
        }
        var file = stat()
        guard lstat(url.path, &file) == 0 else {
            if errno == ENOENT { return nil }
            throw StudioError("Could not check this export destination.")
        }
        guard file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1 else {
            throw StudioError("Choose a new destination instead of a folder or linked file.")
        }
        device = file.st_dev
        inode = file.st_ino
        seconds = file.st_ctimespec.tv_sec
        nanoseconds = file.st_ctimespec.tv_nsec

        var targets = [file]
        func protect(_ input: URL) throws {
            var item = stat()
            if stat(input.path, &item) == 0,
               targets.contains(where: { $0.st_dev == item.st_dev && $0.st_ino == item.st_ino }) {
                throw StudioError("Choose a destination separate from the rules, events and linked history assets.")
            }
        }
        if let events { try protect(events) }
        guard let project else { return }
        try protect(project)
        let saved = try HistoryTimeline(data: Data(contentsOf: project), tool: Studio.cli)
        // The shared journal keeps its state snapshots private. Decode only
        // their reference lists, without restoring the historical projects.
        struct Links: Decodable { let references: [HistoryReference] }
        struct Change: Decodable { let before, after: Links }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var paths = Set<String>()
        for timeline in [saved, history].compactMap({ $0 }) {
            guard timeline.warnings.isEmpty else {
                throw StudioError("Recover this project's history before replacing existing files.")
            }
            paths.formUnion(timeline.references.map(\.path))
            for step in timeline.steps {
                try Task.checkCancellation()
                let change = try decoder.decode(Change.self, from: encoder.encode(step))
                paths.formUnion(change.before.references.map(\.path))
                paths.formUnion(change.after.references.map(\.path))
            }
        }
        guard !paths.isEmpty else { return }
        // A folder pin covers a manifest. A replacement further down, e.g.
        // sweeps/sweep-01.json, can invalidate that manifest without changing
        // its hash. Compare the actual parents even via an alias to a subfolder.
        var parent = url.resolvingSymlinksInPath().deletingLastPathComponent()
        while parent.pathComponents.count > 1 {
            var folder = stat()
            guard stat(parent.path, &folder) == 0 else {
                throw StudioError("Could not check the export folder.")
            }
            targets.append(folder)
            parent.deleteLastPathComponent()
        }
        // A command can also open the project through a symlink in a different folder.
        let roots = Set([project.deletingLastPathComponent(), project.resolvingSymlinksInPath().deletingLastPathComponent()])
        for root in roots {
            for path in paths {
                try protect(root.appendingPathComponent(path))
            }
        }
    }
}

private struct CheckedExport {
    let url, folder, staged: URL
    let project, events: URL?
    let prior: ExportFile?

    init(to url: URL, project: URL?, events: URL? = nil, history: HistoryTimeline? = nil) throws {
        try Task.checkCancellation()
        self.url = url
        self.project = project
        self.events = events
        prior = try ExportFile(at: url, project: project, events: events, history: history)
        folder = url.deletingLastPathComponent().appendingPathComponent(".hc-export-\(UUID().uuidString)", isDirectory: true)
        staged = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: url.pathExtension.lowercased() == "tactilelibrary")
    }

    func publish(history: HistoryTimeline? = nil) throws {
        try Task.checkCancellation()
        guard try ExportFile(at: url, project: project, events: events, history: history) == prior else {
            throw StudioError("The output changed during export. Choose the destination again.")
        }
        try Task.checkCancellation()
        if prior == nil {
            try FileManager.default.moveItem(at: staged, to: url)
        } else {
            guard try staged.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw StudioError("Choose a new library folder.")
            }
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}

extension Engine {
    static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// One finite stereo actuator clip on a single named track.
    static func clipPattern(frames: Int, name: String, clip: String, track: (id: String, name: String)) throws -> Data {
        let data: [String: Any] = ["path": clip, "gain": 1, "trimStart": 0,
                                   "trimEnd": Double(frames) / 3000, "side": "both"]
        let events: [[String: Any]] = [["id": "actuators", "time": 0, "type": "audio", "clip": data]]
        let entry: [String: Any] = ["id": track.id, "name": track.name, "isMuted": false, "events": events]
        return try encode(["schemaVersion": 1, "name": name, "tracks": [entry]])
    }

    static func pattern(_ bake: Bake, name: String, clip: String? = nil, state: Bool = false) throws -> Data {
        let track = state ? (id: "states", name: "States") : (id: "contacts", name: "Contacts")
        if let clip { return try clipPattern(frames: bake.frames, name: name, clip: clip, track: track) }
        var events: [[String: Any]] = []
        for (i, r) in bake.recipes.enumerated() {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            for (side, x) in [("left", -1.0), ("right", 1.0)] {
                let gain = bake.gains[r.kind.rawValue] ?? 1
                let intensity = min(1, gain * r.level * sqrt(0.5 * (1 + x * r.pan)))
                let effect: [String: [String: Double]]
                switch r.kind {
                case .impact:
                    effect = ["click": ["intensity": intensity, "frequency": r.hz]]
                case .detent:
                    effect = ["detent": ["intensity": intensity, "frequency": r.hz]]
                case .slide, .roll, .fracture:
                    effect = ["texture": ["intensity": intensity, "grainRate": r.grains, "duration": r.duration]]
                }
                events.append(["id": "\(i)-\(side)", "time": Double(r.start) / 3000,
                               "type": "effect", "effect": effect, "side": side])
            }
        }
        let entry: [String: Any] = ["id": track.id, "name": track.name, "isMuted": false, "events": events]
        return try encode(["schemaVersion": 1, "name": name, "tracks": [entry]])
    }

    static func trigger(_ project: Project, title: String? = nil) throws -> Data {
        let press = project.bench.press
        let values = try press?.compile(project.bench.materials).map(\.strength) ?? resistance(project)
        let effect: [String: Any] = ["type": "multiplePositionFeedback", "strengths": values]
        let dial: [String: Any] = ["id": press == nil ? "dial" : "press",
                                   "name": title ?? (press == nil ? "Two-stop dial" : "Material press"),
                                   "side": "right", "effect": effect]
        return try encode(["schemaVersion": 1, "format": "tactile.trigger",
                           "name": title ?? (press == nil ? "Dial resistance" : "Material press"), "effects": [dial]])
    }

    static func actuatorClip(_ bake: Bake) -> Data { actuatorClip(samples: bake.samples) }

    static func actuatorClip(samples: [Int8]) -> Data {
        let frames = samples.count / 2
        // Tactile stores sampled actuator data in the WAV container. The 8-bit drive values
        // are left-aligned in 16-bit samples, making signed values losslessly recoverable.
        var data = Data()
        func u16(_ n: Int) {
            data.append(UInt8(truncatingIfNeeded: n))
            data.append(UInt8(truncatingIfNeeded: n >> 8))
        }
        func u32(_ n: Int) { u16(n); u16(n >> 16) }
        data.append(contentsOf: "RIFF".utf8)
        u32(36 + 4 * frames)
        data.append(contentsOf: "WAVEfmt ".utf8)
        u32(16); u16(1); u16(2); u32(3000); u32(12000); u16(4); u16(16)
        data.append(contentsOf: "data".utf8)
        u32(4 * frames)
        for x in samples { u16(Int(x) << 8) }
        return data
    }

    /// Use the same format encoders for CLI destinations and the editor's explicit menu choices.
    public static func export(_ project: Project, to url: URL) throws {
        try export(project, as: url.pathExtension.lowercased(), to: url)
    }

    /// Keep the three-argument function available to clients that pass it as a callback.
    public static func export(_ project: Project, as format: String, to url: URL) throws {
        try export(project, as: format, to: url, reusing: nil)
    }

    public static func export(_ project: Project, as format: String, to url: URL, reusing session: Session?) throws {
        try Task.checkCancellation()
        guard url.pathExtension.lowercased() == format else { throw StudioError("Choose a .\(format) filename.") }
        let data: Data
        switch format {
        case "tactilepattern":
            guard project.bench.states == nil else {
                throw StudioError("Continuous states require a sampled library or a signed 8-bit drive export.")
            }
            let result = try session?.matchingBake(for: project) ?? Bake(project)
            data = try pattern(result, name: project.name)
        case "tactiletrigger": data = try trigger(project)
        case "s8":
            let bake = try session?.matchingBake(for: project) ?? Bake(project)
            data = bake.samples.withUnsafeBytes { Data($0) }
        case "tactilelibrary":
            try currentLibrary(project, output: url, reusing: session)
            return
        default: throw StudioError("Choose a .tactilepattern, .tactiletrigger, .s8 or .tactilelibrary destination.")
        }
        // Encoding can finish after the user cancels, even on a warm preview.
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    /// The sheet has independent rule and event selectors. A rules document carries
    /// its own bench, which must never replace the selected current contact or sequence.
    public static func library(current: Project, rules: Project?, events: URL?, output: URL) throws {
        var project = rules ?? current
        if let events {
            _ = try library(project, events: events, output: output)
            return
        }
        if rules != nil {
            project.name = current.name
            project.input = current.input
            project.inputName = current.inputName
            project["mass"] = current["mass"]
            project["height"] = current["height"]
            var bench = current.bench
            let recipe = project.bench
            let ids = Set(recipe.materials.map(\.id))
            bench.materials = recipe.materials + bench.materials.filter { !ids.contains($0.id) }
            bench.rules = recipe.rules
            bench.width = recipe.width
            bench.zones = recipe.zones
            bench.press = recipe.press
            bench.states = recipe.states
            project.bench = bench
        }
        try currentLibrary(project, output: output, reusing: nil)
    }

    private static func currentLibrary(_ project: Project, output: URL, reusing session: Session?) throws {
        let single = project.bench.singleEvent
        let source = single ? nil : project.inputName.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        // Bake ignores embedded events in single-contact mode. Retain those bytes
        // here so the session can match the full document that produced the preview.
        try writeLibrary(project, count: 1, output: output, reusing: session) { _ in (source ?? project.name, project.input) }
    }

    public static func library(_ project: Project, events: URL, output: URL) throws -> Int {
        try Task.checkCancellation()
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: events.path, isDirectory: &isDirectory) else {
            throw StudioError("No event input at \(events.lastPathComponent).")
        }
        let files = isDirectory.boolValue
            ? try fm.contentsOfDirectory(at: events, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { $0.pathExtension.lowercased() == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            : [events]
        guard !files.isEmpty else { throw StudioError("No JSON event files in \(events.lastPathComponent).") }
        var sequence = project
        sequence.bench.singleEvent = false
        try writeLibrary(sequence, count: files.count, output: output) { index in
            let file = files[index]
            return (file.deletingPathExtension().lastPathComponent, try Data(contentsOf: file))
        }
        return files.count
    }

    static func writeLibrary(_ project: Project, count: Int, output: URL, reusing session: Session? = nil,
                             item: (Int) throws -> (String, Data?)) throws {
        try stageLibrary(name: project.name, output: output) { staging in
            try contactEntries(project, count: count, staging: staging, reusing: session, item: item)
        }
    }

    private static func contactEntries(_ project: Project, count: Int, staging: URL, reusing session: Session?,
                                       item: (Int) throws -> (String, Data?)) throws -> [[String: Any]] {
        var entries: [[String: Any]] = []
        for index in 0..<count {
            try Task.checkCancellation()
            var p = project
            let (name, input) = try item(index)
            p.input = input
            let bake: Bake
            do { bake = try session?.matchingBake(for: p) ?? Bake(p) }
            catch let error as StudioError { throw StudioError("\(name): \(error.message)") }
            let id = String(format: "contact-%04d", index + 1)
            let clip = id + ".wav"
            let filename = id + ".tactilepattern"
            let audio = actuatorClip(bake)
            try Task.checkCancellation()
            try audio.write(to: staging.appendingPathComponent(clip), options: .atomic)
            try pattern(bake, name: name, clip: clip).write(to: staging.appendingPathComponent(filename), options: .atomic)
            entries.append(["id": id, "kind": "pattern", "file": filename, "category": "contacts", "title": name,
                            "tags": Array(Set(bake.recipes.map { $0.kind.rawValue })).sorted(),
                            "summary": "\(bake.recipes.count) events, \(bake.frames) stereo frames at 3 kHz"])
        }
        let press = project.bench.press != nil
        let id = press ? "press" : "dial"
        let file = id + ".tactiletrigger"
        try trigger(project).write(to: staging.appendingPathComponent(file), options: .atomic)
        entries.append(["id": id, "kind": "trigger", "file": file,
                        "category": "mechanisms", "title": press ? "Material press" : "Two-stop dial", "tags": [id],
                        "summary": press ? "Static uncalibrated material resistance." : "Two resistance peaks across ten positions."])
        return entries
    }

    static func stageLibrary(name: String, output: URL, write: (URL) throws -> [[String:Any]]) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard !fm.fileExists(atPath: output.path) else { throw StudioError("Choose a new library folder.") }
        let staging = output.deletingLastPathComponent().appendingPathComponent(".hc-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let entries = try write(staging)
        try Task.checkCancellation()
        try encode(["schemaVersion": 1, "format": "tactile.library", "name": name, "entries": entries])
            .write(to: staging.appendingPathComponent("index.json"), options: .atomic)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: output)
    }

    /// Keep the bake off the main actor. A link can change without changing
    /// the actual bench, so ask the live document again before publishing.
    @concurrent public static func writeEditorExport(to destination: URL,
        document: @MainActor @Sendable () -> (URL?, HistoryTimeline?),
        write: @Sendable (URL) throws -> Void) async throws {
        let (source, history) = await document()
        let output = try CheckedExport(to: destination, project: source, history: history)
        defer { output.cleanUp() }
        try write(output.staged)
        let (current, updated) = await document()
        guard current == source else {
            throw StudioError("The project moved during export. Choose the destination again.")
        }
        try output.publish(history: updated)
    }

    public static func run(_ arguments: [String]) throws -> String {
        func url(_ i: Int) -> URL { URL(fileURLWithPath: arguments[i]) }
        if arguments.count == 3, arguments[0] == "demo", arguments[1] == "--out" {
            let output = url(2)
            guard output.pathExtension.lowercased() == Studio.projectExtension else {
                throw StudioError("Choose a new .\(Studio.projectExtension) file.")
            }
            try Project().encoded().write(to: output, options: .withoutOverwriting)
            return arguments[2]
        }
        if arguments.count == 4, arguments[2] == "--out", ["export", "trigger"].contains(arguments[0]) {
            let source = url(1), output = url(3)
            let target = try CheckedExport(to: output, project: source)
            defer { target.cleanUp() }
            let project = try Project.read(Data(contentsOf: source))
            let trigger = arguments[0] == "trigger"
            let format = trigger ? "tactiletrigger" : output.pathExtension.lowercased()
            try export(project, as: format, to: target.staged)
            try target.publish()
            return trigger ? "Wrote \(arguments[3])." : arguments[3]
        }
        if arguments.first == "calibrate" { return try CalibrationSession.command(arguments) }
        if arguments.first == "bake", arguments.count >= 4, arguments[3] == "--profiles" {
            return try profileCommand(arguments)
        }
        if arguments.first == "states" { return try stateCommand(arguments) }
        if arguments.first == "timing" { return try timingCommand(arguments) }
        if arguments.first == "events" { return try ContactSequence.command(arguments) }
        if ["press","press-sweep"].contains(arguments.first ?? ""), arguments.count >= 2, arguments.count.isMultiple(of: 2) {
            let source = try RulesEdit(url(1))
            var project = source.project
            let bench = project.bench
            var press = bench.press ?? PressAction(material: bench.b)
            var output: URL?
            var seen: Set<String> = []
            for i in stride(from: 2, to: arguments.count, by: 2) {
                guard seen.insert(arguments[i]).inserted else { throw StudioError(help) }
                switch arguments[i] {
                case "--material": press.material = arguments[i + 1]
                case "--depths-um":
                    guard !seen.contains("--step-um") else { throw StudioError(help) }
                    let values = arguments[i+1].split(separator:",",omittingEmptySubsequences:false)
                    guard values.count==10 else { throw StudioError("Expected ten comma-separated depths in micrometres.") }
                    press.depthTableM = try values.map {
                        guard let d = Double($0),d.isFinite else { throw StudioError("Invalid depth in micrometres.") }
                        return d/1e6
                    }
                case "--step-um":
                    guard !seen.contains("--depths-um"), let step = Double(arguments[i+1]) else { throw StudioError(help) }
                    press.travelToDepthM = step/1e6
                case "--full-force-n":
                    guard let force = Double(arguments[i+1]) else { throw StudioError(help) }
                    press.calibrationForceN = force
                case "--click-level":
                    guard let level = Double(arguments[i+1]) else { throw StudioError(help) }
                    press.clickLevel = level
                case "--yield-n":
                    guard let force = Double(arguments[i+1]),force.isFinite,force>=0 else { throw StudioError(help) }
                    press.yieldForceN = force==0 ? nil:force
                case "--on-yield":
                    guard let policy = PressAction.Response(rawValue:arguments[i+1]) else { throw StudioError(help) }
                    press.onYield = policy
                case "--out": output = url(i + 1)
                default: throw StudioError(help)
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let report = try press.compile(bench.materials)
            if arguments[0]=="press-sweep" {
                guard output == nil else { throw StudioError(help) }
                return String(decoding:try encoder.encode(press.sweep(bench.materials)),as:UTF8.self)
            }
            if let output {
                guard output.pathExtension == Studio.projectExtension else { throw StudioError(help) }
                project.bench.press = press
                let bytes = try source.encoded(project, op: "Edit Material Press", keepHistory: true)
                try bytes.write(to: output, options: .withoutOverwriting)
            }
            return String(decoding: try encoder.encode(report), as: UTF8.self)
        }
        if arguments.count == 7, arguments[0] == "bake", arguments[1] == "--rules",
           arguments[3] == "--events", arguments[5] == "--library" {
            let project = try Project.read(Data(contentsOf: url(2)))
            let count = try library(project, events: url(4), output: url(6))
            return "Baked \(count) patterns and one mechanism in \(arguments[6])."
        }
        if arguments.first == "render", arguments.count == 4 || arguments.count == 6,
           arguments[arguments.count-2] == "--out" {
            let destination = url(arguments.count - 1)
            guard destination.pathExtension.lowercased() == "s8" else { throw StudioError("Choose a .s8 filename.") }
            let target = try CheckedExport(to: destination, project: url(1), events: arguments.count == 6 ? url(3) : nil)
            defer { target.cleanUp() }
            var p = try Project.read(Data(contentsOf: url(1)))
            if arguments.count == 6 {
                guard arguments[2] == "--events" else { throw StudioError(help) }
                p.bench.singleEvent = false
                p.inputName = url(3).lastPathComponent
                p.input = try Data(contentsOf: url(3))
            }
            let bake: Bake
            do { bake = try Bake(p) }
            catch let error as StudioError {
                throw StudioError("\(p.inputName ?? url(1).lastPathComponent): \(error.message)")
            }
            try bake.samples.withUnsafeBytes { try Data($0).write(to: target.staged) }
            try target.publish()
            return "\(bake.frames) stereo frames, \(bake.peakVoices) peak voices, \(bake.stolen) steals."
        }
        throw StudioError(help)
    }

    /// Creates a state project, or copies one with edited heartbeat or proximity settings.
    static func stateCommand(_ arguments: [String]) throws -> String {
        var options = Array(arguments.dropFirst())
        var source: RulesEdit?
        if let path = options.first, !path.hasPrefix("--") {
            source = try RulesEdit(URL(fileURLWithPath: path))
            options.removeFirst()
        }
        var project = source?.project ?? Project()
        guard options.count >= 2, options.count.isMultiple(of: 2) else { throw StudioError(help) }
        var mix = project.bench.states ?? StateMix()
        var output: String?
        var fixed = false
        var seen: Set<String> = []
        func table(_ text: String) throws -> [Double] {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            let values = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == ProximityCurve.points, values.count == parts.count,
                  values.allSatisfy(\.isFinite) else {
                throw StudioError("Expected five comma-separated proximity values.")
            }
            return values
        }
        for i in stride(from: 0, to: options.count, by: 2) {
            guard seen.insert(options[i]).inserted else { throw StudioError(help) }
            switch options[i] {
            case "--carrier-hz":
                guard let hz = Double(options[i+1]) else { throw StudioError(help) }
                mix.carrierHz = hz
            case "--gap-fraction":
                guard let fraction = Double(options[i+1]) else { throw StudioError(help) }
                mix.gapFraction = fraction
            case "--proximity-rates":
                var curve = mix.proximityCurve ?? ProximityCurve()
                curve.rateHz = try table(options[i+1])
                mix.proximityCurve = curve
            case "--proximity-strengths":
                var curve = mix.proximityCurve ?? ProximityCurve()
                curve.strength = try table(options[i+1])
                mix.proximityCurve = curve
            case "--proximity-curve":
                guard options[i+1] == "fixed" else { throw StudioError(help) }
                fixed = true
            case "--out": output = options[i+1]
            default: throw StudioError(help)
            }
        }
        // Restoring the fixed mapping excludes supplying a table in the same call.
        guard let output, URL(fileURLWithPath: output).pathExtension == Studio.projectExtension,
              !fixed || seen.isDisjoint(with:["--proximity-rates","--proximity-strengths"]) else { throw StudioError(help) }
        if fixed { mix.proximityCurve = nil }
        project.bench.states = mix
        let bytes = try source?.encoded(project, op: "Edit Continuous States", keepHistory: true) ?? project.encoded()
        try bytes.write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
        return output
    }
}
