import Foundation
import CryptoKit

/// A folder of immutable files. An answer must refer to the current numbered
/// trial and match the exact pair. Concurrent writers cannot replace an answer.
public struct CalibrationSession: Sendable {
    public enum Choice: String, Codable, Sendable, CaseIterable { case a = "A", b = "B", tie, skip }

    private struct Answer: Codable, Equatable, Sendable {
        let number: Int
        let mode: CalibrationPlan.Mode
        let planHash, pairHash: String
        let date: Date
        let choice: Choice
        let feltBoth: Bool
        /// Present only when the answer came from a controller host's answer file.
        let host: HostedAnswer?
    }

    /// What a controller host reported with its answer. Self-reported, like the rest of a session.
    public struct HostedAnswer: Codable, Sendable, Equatable {
        public enum Fidelity: String, Codable, Sendable {
            /// The host reproduces the stimulus as designed (adaptive-trigger effects).
            case faithful
            /// The host plays a coarser signal than the one designed (sampled actuator clips).
            case approximate
        }
        public let app, mode: String
        public let fidelity: Fidelity
        /// Trigger gain the host held for the session, 0 to 1.
        public let gain: Double
        public let controllerModel: String
        /// The session label typed on the host.
        public let session: String
        public let answeredAt: Date
        public let feltBoth: Bool
        public let skipReason: String?
    }

    public struct Result: Codable, Sendable {
        public let axis: CalibrationPlan.Axis
        public let low, high: Double
        public let unit: String
        public let lowVotes, highVotes, tied, skipped: Int
        public let chosen: Double?
        /// Answers a host gave on an approximate signal. They are counted here and in no vote.
        public let approximate: Int?
    }

    private struct HostedTrial: Codable {
        let trial: Int
        let axis: CalibrationPlan.Axis
        let app, mode: String
        let fidelity: HostedAnswer.Fidelity
        let gain: Double
        let controllerModel: String
    }

    private struct Report: Codable {
        let schemaVersion: Int
        let mode: CalibrationPlan.Mode
        let controllerModel: String?
        let createdAt, completedAt: Date
        let materialID: String
        let radiusM, depthPerZoneM, bpm: Double
        let depthTableM: [Double]?
        let repetitions: Int
        let seed: UInt32
        let sessionID: UUID
        let results: [Result]
        /// Trials answered through a controller host, when there are any.
        let hosted: [HostedTrial]?
    }

    public let folder: URL
    public let plan: CalibrationPlan
    private let planHash: String
    private let answers: [Answer]
    public let prepared: Bool
    public var completed: Int { answers.count }
    public var count: Int { plan.repetitions * CalibrationPlan.Axis.allCases.count }
    public var isComplete: Bool { completed == count }
    public var nextAxis: CalibrationPlan.Axis? { isComplete ? nil : plan.schedule[completed].axis }
    public var pairFolder: URL { folder.appendingPathComponent(Self.index("pair",completed+1)) }

    private static func index(_ name: String, _ n: Int) -> String { String(format:"%@-%02d",name,n) }
    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data:bytes).map{ String(format:"%02x",$0) }.joined()
    }
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(value)
    }
    private static let maximumRecordBytes = 128 * 1024

    private static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              (1...maximumRecordBytes).contains(size) else { throw StudioError("Expected a small, regular calibration file.") }
        let bytes = try Data(contentsOf:url)
        guard bytes.count == size else { throw StudioError("A calibration file changed during reading.") }
        return bytes
    }
    private static func checkFolder(_ url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty else { throw StudioError("Use a local session folder.") }
        let info = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else {
            throw StudioError("Open a session folder directly.")
        }
    }
    /// Publish a complete folder on the same filesystem. Never replace output.
    private static func write(_ files: [String:Data], to url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try checkFolder(parent)
        guard !fm.fileExists(atPath:url.path) else { throw StudioError("Choose a new folder name.") }
        let stage = parent.appendingPathComponent(".pair-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:stage) }
        for (name,data) in files { try data.write(to:stage.appendingPathComponent(name),options:.withoutOverwriting) }
        try fm.moveItem(at:stage,to:url)
    }

    public static func create(_ plan: CalibrationPlan, at folder: URL) throws -> Self {
        try plan.validate()
        let bytes = try encode(plan)
        guard bytes.count <= maximumRecordBytes else { throw StudioError("The selected material description is too large.") }
        try write(["plan.json":bytes,"plan.sha256":Data(digest(bytes).utf8)],to:folder)
        return try Self(opening:folder)
    }

    private static func files(_ plan: CalibrationPlan, _ pair: CalibrationPlan.Pair) throws -> [String:Data] {
        let a = try plan.stimulus(pair.axis,high:pair.highFirst)
        let b = try plan.stimulus(pair.axis,high:!pair.highFirst)
        guard a != b, !a.isEmpty, !b.isEmpty else { throw StudioError("Both candidates produced the same output.") }
        return ["A."+pair.axis.suffix:a,"B."+pair.axis.suffix:b]
    }

    private static func verifyPair(_ url: URL, _ files: [String:Data]) throws -> String {
        try checkFolder(url)
        var concatenated = ""
        for name in files.keys.sorted() {
            let data = try read(url.appendingPathComponent(name))
            guard data == files[name] else { throw StudioError("A/B files changed. Restore the original pair before recording.") }
            concatenated += name + digest(data)
        }
        return digest(Data(concatenated.utf8))
    }

    public init(opening folder: URL) throws {
        try Self.checkFolder(folder)
        let bytes = try Self.read(folder.appendingPathComponent("plan.json"))
        let hash = Self.digest(bytes)
        guard try Self.read(folder.appendingPathComponent("plan.sha256")) == Data(hash.utf8) else {
            throw StudioError("The calibration plan has changed.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let plan = try decoder.decode(CalibrationPlan.self,from:bytes)
        try plan.validate()
        let names = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        let answerNames = Set(names.filter { $0.hasPrefix("answer-") })
        let pairNames = Set(names.filter { $0.hasPrefix("pair-") })
        let schedule = plan.schedule
        let invalid = StudioError("Missing, out-of-order or inconsistent calibration records.")
        guard answerNames.count <= schedule.count, pairNames.count >= answerNames.count,
              pairNames.count <= min(schedule.count,answerNames.count+1) else { throw invalid }
        var records = [Answer]()
        var cached = [CalibrationPlan.Axis:(Data,Data)]()
        var triedGain: Double?
        for i in 0..<pairNames.count {
            let pairName = Self.index("pair",i+1)
            guard pairNames.contains(pairName) else { throw invalid }
            let trial = schedule[i]
            let axis = trial.axis
            if cached[axis] == nil {
                cached[axis] = try (plan.stimulus(axis,high:false),plan.stimulus(axis,high:true))
            }
            guard let (lo,hi) = cached[axis], lo != hi else { throw invalid }
            let payloads = ["A."+axis.suffix:trial.highFirst ? hi:lo,"B."+axis.suffix:trial.highFirst ? lo:hi]
            let pairDigest = try Self.verifyPair(folder.appendingPathComponent(pairName),payloads)
            if i == answerNames.count { break }
            let answerName = Self.index("answer",i+1)+".json"
            guard answerNames.contains(answerName) else { throw invalid }
            let response = try decoder.decode(Answer.self,from:Self.read(folder.appendingPathComponent(answerName)))
            guard response.mode == plan.mode, response.planHash == hash, response.number == i+1,
                  response.pairHash == pairDigest, response.date >= (records.last?.date ?? plan.createdAt),
                  response.date.timeIntervalSinceNow <= 60,
                  response.feltBoth == (plan.mode == .operatorReported && response.choice != .skip)
            else { throw invalid }
            if let host = response.host {
                guard host.app == Self.hostApp, host.fidelity == Self.fidelity(axis),
                      host.mode == (host.fidelity == .faithful ? "trigger" : "rendered"),
                      host.feltBoth == (response.choice != .skip),
                      host.skipReason == nil || response.choice == .skip,
                      host.answeredAt >= plan.createdAt.addingTimeInterval(-300),
                      host.answeredAt.timeIntervalSince(response.date) <= 300,
                      (0...1).contains(host.gain) else { throw invalid }
                if response.choice != .skip {
                    if let triedGain, host.gain != triedGain { throw invalid }
                    triedGain = host.gain
                }
            }
            records.append(response)
        }
        self.folder = folder
        self.plan = plan
        planHash = hash
        answers = records
        prepared = pairNames.count > records.count
    }

    private func checkCursor() throws {
        let saved = try Self(opening:folder)
        guard saved.planHash == planHash, saved.answers == answers, saved.prepared == prepared else {
            throw StudioError("The session or its answers changed. Reopen it before continuing.")
        }
    }

    /// Validate again at commit time. The document stores the chosen numbers,
    /// never the session ID, model, host reports, votes or folder URL.
    public func applying(_ axes: Set<CalibrationPlan.Axis>, to project: Project) throws -> Project {
        guard !axes.isEmpty else { throw StudioError("Select at least one preference.") }
        try checkCursor()
        let rows = try adjustments(for: project)
        var updated = project
        for row in rows where axes.contains(row.axis) {
            guard row.blockedReason == nil, let value = row.chosen else {
                throw StudioError(row.blockedReason ?? "This comparison has no preference.")
            }
            switch row.axis {
            case .materialForce: updated.bench.press?.calibrationForceN = value
            case .yieldClick: updated.bench.press?.clickLevel = value
            case .heartbeatCarrier: updated.bench.states?.carrierHz = value
            case .pulseGap: updated.bench.states?.gapFraction = value
            }
        }
        try updated.bench.validate()
        return updated
    }

    public func preparePair() throws -> Self {
        guard !isComplete else { throw StudioError("All comparisons are complete.") }
        try checkCursor()
        if !prepared { try Self.write(Self.files(plan,plan.schedule[completed]),to:pairFolder) }
        return try Self(opening:folder)
    }

    public func record(trial: Int, choice: Choice, feltBoth: Bool) throws -> Self {
        try record(trial:trial,choice:choice,feltBoth:feltBoth,host:nil)
    }

    private func record(trial: Int, choice: Choice, feltBoth: Bool, host: HostedAnswer?) throws -> Self {
        guard prepared, !isComplete, trial == completed+1 else {
            throw StudioError("Prepare the current numbered pair before answering.")
        }
        guard feltBoth == (plan.mode == .operatorReported && choice != .skip) else {
            throw StudioError("Only operator observations require confirmation of both alternatives.")
        }
        try checkCursor()
        let digest = try Self.verifyPair(pairFolder,Self.files(plan,plan.schedule[completed]))
        let now = Date()
        guard now >= (answers.last?.date ?? plan.createdAt) else { throw StudioError("Check the system date before recording.") }
        let answer = Answer(number:trial,mode:plan.mode,planHash:planHash,pairHash:digest,date:now,choice:choice,
                            feltBoth:feltBoth,host:host)
        // The session adds metadata to a host answer. Check the final record
        // before creating an immutable file that could prevent reopening.
        let bytes = try Self.encode(answer)
        guard bytes.count <= Self.maximumRecordBytes else {
            throw StudioError("The answer with session details exceeds 128 KiB. Try a smaller answer for this trial.")
        }
        let file = folder.appendingPathComponent(Self.index("answer",trial)+".json")
        try bytes.write(to:file,options:.withoutOverwriting)
        return try Self(opening:folder)
    }

    /// No candidate values are shown through the workflow before completion.
    /// Ignore a position-only preference and abstain on a tie or one-sided test.
    public func results() throws -> [Result] {
        guard isComplete else { throw StudioError("Complete all comparisons before revealing results.") }
        let schedule = plan.schedule
        return try CalibrationPlan.Axis.allCases.map { axis in
            var low = 0, high = 0, tied = 0, skipped = 0
            var highFirst = 0, lowFirst = 0, approximate = 0
            for (pair,answer) in zip(schedule,answers) where pair.axis == axis {
                // A preference felt on a coarser signal could pick the wrong setting, so it never votes.
                if answer.host?.fidelity == .approximate, answer.choice != .skip {
                    approximate += 1
                    continue
                }
                switch answer.choice {
                case .skip: skipped += 1
                case .tie: tied += 1
                case .a,.b:
                    if pair.highFirst { highFirst += 1 } else { lowFirst += 1 }
                    if (answer.choice == .a) == pair.highFirst { high += 1 } else { low += 1 }
                }
            }
            let a = try plan.value(axis,high:false), b = try plan.value(axis,high:true)
            var chosen: Double?
            if plan.mode == .operatorReported && highFirst > 0 && highFirst == lowFirst && low != high {
                chosen = low > high ? a:b
            }
            return Result(axis:axis,low:a,high:b,unit:axis.unit,lowVotes:low,highVotes:high,tied:tied,skipped:skipped,chosen:chosen,
                          approximate:approximate == 0 ? nil : approximate)
        }
    }

    /// Trials answered on an approximate host signal, which are reported apart from the votes.
    public var approximateAnswers: Int {
        answers.filter { $0.host?.fidelity == .approximate && $0.choice != .skip }.count
    }

    public func exportResults(to destination: URL) throws {
        try checkCursor()
        let rows = try results()
        guard let date = answers.last?.date else { throw StudioError("No completed comparisons.") }
        let schedule = plan.schedule
        let hosted = answers.compactMap { answer in
            answer.host.map {
                HostedTrial(trial:answer.number,axis:schedule[answer.number-1].axis,app:$0.app,mode:$0.mode,
                            fidelity:$0.fidelity,gain:$0.gain,controllerModel:$0.controllerModel)
            }
        }
        let report = Report(schemaVersion:plan.schemaVersion,mode:plan.mode,controllerModel:plan.controllerModel,
            createdAt:plan.createdAt,completedAt:date,materialID:plan.material.id,radiusM:plan.radiusM,
            depthPerZoneM:plan.depthPerZoneM,bpm:plan.bpm,depthTableM:plan.depthTableM,repetitions:plan.repetitions,seed:plan.seed,
            sessionID:plan.sessionID,results:rows,hosted:hosted.isEmpty ? nil : hosted)
        var files = ["results.json":try Self.encode(report)]
        for result in rows {
            if let value = result.chosen {
                files[result.axis.rawValue+"."+result.axis.suffix] = try plan.stimulus(result.axis,high:value == result.high)
            }
        }
        try Self.write(files,to:destination)
    }
}

// MARK: Answers from a controller host

extension CalibrationSession {
    /// The only host whose answer files are read: the Haptic Preview iPhone app.
    public static let hostApp = "haptic-preview"

    /// The answer file a host writes for one trial. Unknown fields are ignored.
    private struct HostFile: Decodable {
        struct Host: Decodable { let app, mode: String }
        let session: String
        let trial: Int
        let choice: Choice
        let feltBoth: Bool
        let host: Host
        let pairSHA256: String
        let fidelity: HostedAnswer.Fidelity
        let gain: Double
        let controllerModel: String
        let answeredAt: Date
        let skipReason: String?
    }

    private static func fidelity(_ axis: CalibrationPlan.Axis) -> HostedAnswer.Fidelity {
        axis == .materialForce ? .faithful : .approximate
    }

    /// The host's report stored with the newest answer, if a host gave it.
    public var lastHostedAnswer: HostedAnswer? { answers.last?.host }

    /// Records the answer a host wrote for the current trial. The pair the host
    /// played must hash to this session's own digest of the current pair, and
    /// the answer then goes through the same path as a typed one, so this
    /// session stays the only writer of its folder.
    ///
    /// A rehearsal session stores the choice as practice without a
    /// confirmation, as it does for a typed answer.
    public func record(answerFile url: URL) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file: HostFile
        do { file = try decoder.decode(HostFile.self,from:Self.read(url)) }
        catch let error as StudioError { throw error }
        catch { throw StudioError("This is not a Haptic Preview answer file.") }
        guard file.host.app == Self.hostApp else {
            throw StudioError("The answer file comes from an unknown host.")
        }
        guard prepared, !isComplete else { throw StudioError("Prepare the current numbered pair before answering.") }
        guard file.trial == completed+1 else {
            throw StudioError("The answer file is for trial \(file.trial). The session is at trial \(completed+1).")
        }
        let trial = plan.schedule[completed]
        let expected = Self.fidelity(trial.axis)
        guard file.fidelity == expected, file.host.mode == (expected == .faithful ? "trigger" : "rendered") else {
            throw StudioError("The answer file describes a different kind of pair than this trial.")
        }
        guard file.gain.isFinite, (0...1).contains(file.gain) else {
            throw StudioError("The answer file has no usable gain.")
        }
        guard file.feltBoth == (file.choice != .skip), file.skipReason == nil || file.choice == .skip else {
            throw StudioError("A host answer needs confirmation of both alternatives unless it is a skip.")
        }
        if file.choice != .skip,
           let earlier = answers.last(where: { $0.host != nil && $0.choice != .skip })?.host, earlier.gain != file.gain {
            throw StudioError("The host gain changed during the session. Keep one gain for every pair.")
        }
        guard file.answeredAt >= plan.createdAt.addingTimeInterval(-300),
              file.answeredAt.timeIntervalSinceNow <= 300 else {
            throw StudioError("The answer file's time is outside this session.")
        }
        let digest = try Self.verifyPair(pairFolder,Self.files(plan,trial))
        guard file.pairSHA256 == digest else {
            throw StudioError("The answer was given for a different pair. Send the current A and B to the host again.")
        }
        let host = HostedAnswer(app:file.host.app,mode:file.host.mode,fidelity:file.fidelity,gain:file.gain,
                                controllerModel:file.controllerModel,session:file.session,answeredAt:file.answeredAt,
                                feltBoth:file.feltBoth,skipReason:file.skipReason)
        return try record(trial:file.trial,choice:file.choice,
                          feltBoth:plan.mode == .operatorReported && file.choice != .skip,host:host)
    }
}
