import Foundation
import CryptoKit

/// A folder of immutable files. An answer must refer to the current numbered
/// trial and match the exact pair. Concurrent writers cannot replace an answer.
public struct CalibrationSession: Sendable {
    public enum Choice: String, Codable, Sendable, CaseIterable { case a = "A", b = "B", tie, skip }

    private struct Answer: Codable, Sendable {
        let number: Int
        let mode: CalibrationPlan.Mode
        let planHash, pairHash: String
        let date: Date
        let choice: Choice
        let feltBoth: Bool
    }

    public struct Result: Codable, Sendable {
        public let axis: CalibrationPlan.Axis
        public let low, high: Double
        public let unit: String
        public let lowVotes, highVotes, tied, skipped: Int
        public let chosen: Double?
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
    private static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              (1...131072).contains(size) else { throw StudioError("Expected a small, regular calibration file.") }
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
        guard bytes.count <= 131072 else { throw StudioError("The selected material description is too large.") }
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
                  response.feltBoth == (plan.mode == .operatorReported && response.choice != .skip) else { throw invalid }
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
        guard saved.planHash == planHash, saved.completed == completed, saved.prepared == prepared else {
            throw StudioError("The session advanced. Reopen it before continuing.")
        }
    }

    public func preparePair() throws -> Self {
        guard !isComplete else { throw StudioError("All comparisons are complete.") }
        try checkCursor()
        if !prepared { try Self.write(Self.files(plan,plan.schedule[completed]),to:pairFolder) }
        return try Self(opening:folder)
    }

    public func record(trial: Int, choice: Choice, feltBoth: Bool) throws -> Self {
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
        let answer = Answer(number:trial,mode:plan.mode,planHash:planHash,pairHash:digest,date:now,choice:choice,feltBoth:feltBoth)
        let file = folder.appendingPathComponent(Self.index("answer",trial)+".json")
        try Self.encode(answer).write(to:file,options:.withoutOverwriting)
        return try Self(opening:folder)
    }

    /// No candidate values are shown through the workflow before completion.
    /// Ignore a position-only preference and abstain on a tie or one-sided test.
    public func results() throws -> [Result] {
        guard isComplete else { throw StudioError("Complete all comparisons before revealing results.") }
        let schedule = plan.schedule
        return try CalibrationPlan.Axis.allCases.map { axis in
            var low = 0, high = 0, tied = 0, skipped = 0
            var highFirst = 0, lowFirst = 0
            for (pair,answer) in zip(schedule,answers) where pair.axis == axis {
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
            return Result(axis:axis,low:a,high:b,unit:axis.unit,lowVotes:low,highVotes:high,tied:tied,skipped:skipped,chosen:chosen)
        }
    }

    public func exportResults(to destination: URL) throws {
        try checkCursor()
        let rows = try results()
        guard let date = answers.last?.date else { throw StudioError("No completed comparisons.") }
        let report = Report(schemaVersion:plan.schemaVersion,mode:plan.mode,controllerModel:plan.controllerModel,
            createdAt:plan.createdAt,completedAt:date,materialID:plan.material.id,radiusM:plan.radiusM,
            depthPerZoneM:plan.depthPerZoneM,bpm:plan.bpm,depthTableM:plan.depthTableM,repetitions:plan.repetitions,seed:plan.seed,
            sessionID:plan.sessionID,results:rows)
        var files = ["results.json":try Self.encode(report)]
        for result in rows {
            if let value = result.chosen {
                files[result.axis.rawValue+"."+result.axis.suffix] = try plan.stimulus(result.axis,high:value == result.high)
            }
        }
        try Self.write(files,to:destination)
    }
}
