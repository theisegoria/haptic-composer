import Foundation
import CryptoKit
import Darwin

/// Imports a `.hapticreview` capture bundle written by the Haptic Preview
/// iPhone app: quick ratings of clips felt on a controller, slow trigger
/// pulls recorded against a designed effect, and side-by-side notes.
///
/// The bundle is checked as a whole (format, version, every file's size and
/// SHA-256, the counts and clip hashes its manifest states) and then stored as
/// `studio.bench` records with gate `device-review`. The records describe the
/// phone and controller, not this Mac, and carry no Git revision, so they
/// never become a baseline and never raise a regression. They are notes from
/// one person on one setup, not calibration results.
public enum DeviceReview {
    public static let format = "io.github.theisegoria.hapticreview"
    public static let fileExtension = "hapticreview"
    public static let maximumVersion = 1
    public static let gate = "device-review"
    public static let usage = "  \(Studio.cli) import-review <bundle.\(fileExtension)> [--out history.jsonl]"

    /// Largest bundle accepted (Studio Link's payload cap).
    static let maximumBundleBytes = 1 << 30
    /// Largest ratings, sweep or side-by-side document read into memory.
    static let maximumDocumentBytes = 64 << 20
    static let maximumSamples = 60_000

    public struct Imported: Sendable, Equatable {
        public let captureID: UUID
        public let ratings, sweeps, comparisons, records: Int
        public let history: URL
    }

    // MARK: Bundle documents. Unknown fields are ignored.

    struct Manifest: Decodable {
        struct App: Decodable { let name, version, build: String }
        struct Device: Decodable { let model, systemVersion: String }
        struct File: Decodable {
            let path, role: String
            let bytes: Int
            let sha256: String
        }
        struct Studio: Decodable {
            let controllerModel: String
            let triggerGain, hapticGain: Double
            let ratingCount, sweepCount: Int
            let clipHashes: [String:String]
        }
        let format: String
        let formatVersion: Int
        let captureId: UUID
        let createdAt: Date
        let app: App
        let device: Device
        let files: [File]
        let studio: Studio
    }

    struct Rating: Decodable {
        let id: UUID
        let clipName, clipSHA256, mode: String
        let triggerGain, hapticGain: Double
        let controllerModel: String
        let felt: Bool
        let strength, match: Int
        let ratedAt: Date
    }

    struct Sweep: Decodable {
        struct Sample: Decodable { let time, armPosition, value: Double }
        let id: UUID
        let side, clipName, clipSHA256, effectType: String
        let triggerGain: Double
        let designedResistance: [Double]
        let controllerModel: String
        let startedAt: Date
        let samples: [Sample]

        /// Only the interval between observations is measured. The phone's
        /// first timestamp may be nonzero, and a lone observation spans zero.
        var spanSeconds: Double {
            guard let first = samples.first, let last = samples.last else { return 0 }
            return last.time - first.time
        }
    }

    struct Comparison: Decodable {
        let id: UUID
        let row, clipName, clipSHA256, verdict: String
        let recordedAt: Date
    }

    struct Review {
        let manifest: Manifest
        var ratings = [Rating](), sweeps = [Sweep](), comparisons = [Comparison]()
    }

    // MARK: Reading and checking

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format:"%02x",$0) }.joined()
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), path != "manifest.json" else { return false }
        return path.split(separator:"/",omittingEmptySubsequences:false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    /// The regular file at `path` inside `bundle`, with no symbolic link on the way, and its size.
    private static func locate(_ path: String, in bundle: URL) throws -> (URL,Int) {
        var url = bundle
        let parts = path.split(separator:"/").map(String.init)
        for (i,part) in parts.enumerated() {
            url.appendPathComponent(part)
            guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey]),
                  info.isSymbolicLink == false else { throw StudioError("The bundle is missing \(path).") }
            if i == parts.count-1 {
                guard info.isRegularFile == true, let size = info.fileSize else {
                    throw StudioError("The bundle is missing \(path).")
                }
                return (url,size)
            }
            guard info.isDirectory == true else { throw StudioError("The bundle is missing \(path).") }
        }
        throw StudioError("The bundle is missing \(path).")
    }

    /// Hashes a file in pieces. The bytes are returned only when `keep` is set.
    private static func digest(_ url: URL, keep: Bool) throws -> (String,Data) {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var hash = SHA256(), kept = Data()
        while let piece = try file.read(upToCount:1 << 20), !piece.isEmpty {
            hash.update(data:piece)
            if keep { kept.append(piece) }
        }
        return (hex(hash.finalize()),kept)
    }

    private static func directoryInfo(_ bundle: URL) throws -> stat {
        var info = stat()
        guard bundle.isFileURL, lstat(bundle.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw StudioError("Choose a .\(fileExtension) bundle folder.")
        }
        return info
    }

    static func read(_ bundle: URL) throws -> Review {
        guard bundle.isFileURL,
              let info = try? bundle.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else {
            throw StudioError("Choose a .\(fileExtension) bundle folder.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let (manifestURL,manifestSize) = try? locate("manifest.json",in:bundle) else {
            throw StudioError("The bundle has no manifest.json.")
        }
        guard manifestSize <= maximumDocumentBytes else { throw StudioError("The bundle's manifest.json is too large.") }
        let bytes = try Data(contentsOf:manifestURL)
        struct Header: Decodable {
            let format: String
            let formatVersion: Int
        }
        guard let header = try? decoder.decode(Header.self,from:bytes) else {
            throw StudioError("The bundle's manifest.json cannot be read.")
        }
        guard header.format == format else {
            throw StudioError("The bundle's format is \(header.format); expected \(format).")
        }
        guard header.formatVersion <= maximumVersion else {
            throw StudioError("The bundle is format version \(header.formatVersion); this importer reads up to version \(maximumVersion).")
        }
        guard header.formatVersion >= 1, let manifest = try? decoder.decode(Manifest.self,from:bytes) else {
            throw StudioError("The bundle's manifest.json cannot be read.")
        }
        var review = Review(manifest:manifest)
        var seen = Set<String>(), total = 0, hasRatings = false, hasComparisons = false
        for file in manifest.files {
            guard isSafe(file.path) else { throw StudioError("The bundle names a file outside itself: \(file.path)") }
            guard seen.insert(file.path).inserted else { throw StudioError("The manifest lists \(file.path) twice.") }
            guard file.bytes >= 0, isDigest(file.sha256) else {
                throw StudioError("The manifest entry for \(file.path) is not valid.")
            }
            guard file.bytes <= maximumBundleBytes - total else {
                throw StudioError("The bundle is larger than the limit of \(maximumBundleBytes) bytes.")
            }
            total += file.bytes
            let (url,size) = try locate(file.path,in:bundle)
            guard size == file.bytes else {
                throw StudioError("\(file.path) is \(size) bytes; the manifest says \(file.bytes).")
            }
            let known = ["ratings","trigger-sweep","side-by-side"].contains(file.role)
            guard !known || size <= maximumDocumentBytes else { throw StudioError("\(file.path) is too large to read.") }
            let (hash,data) = try digest(url,keep:known)
            guard hash == file.sha256, !known || data.count == size else {
                throw StudioError("\(file.path) does not match its SHA-256 in the manifest.")
            }
            do {
                switch file.role {
                case "ratings":
                    guard !hasRatings else { throw StudioError("The bundle has more than one ratings file.") }
                    hasRatings = true
                    review.ratings = try decoder.decode([Rating].self,from:data)
                case "trigger-sweep":
                    review.sweeps.append(try decoder.decode(Sweep.self,from:data))
                case "side-by-side":
                    guard !hasComparisons else { throw StudioError("The bundle has more than one side-by-side file.") }
                    hasComparisons = true
                    review.comparisons = try decoder.decode([Comparison].self,from:data)
                default: break
                }
            } catch let error as StudioError { throw error }
            catch { throw StudioError("\(file.path) cannot be read as a \(file.role) document.") }
        }
        try check(review)
        return review
    }

    /// Ranges, counts and clip hashes: what the manifest states must agree with the documents.
    private static func check(_ review: Review) throws {
        let studio = review.manifest.studio
        func unit(_ values: Double...) -> Bool { values.allSatisfy { $0.isFinite && (0...1).contains($0) } }
        func clip(_ hash: String) -> Bool { hash.isEmpty || isDigest(hash) }
        guard studio.ratingCount == review.ratings.count, studio.sweepCount == review.sweeps.count else {
            throw StudioError("The manifest's rating and sweep counts do not match the bundle's files.")
        }
        guard unit(studio.triggerGain,studio.hapticGain) else { throw StudioError("The manifest's gains are out of range.") }
        var hashes = [String:Set<String>]()
        for item in review.ratings {
            guard ["native","rendered","trigger"].contains(item.mode), (1...5).contains(item.strength),
                  (1...5).contains(item.match), unit(item.triggerGain,item.hapticGain), clip(item.clipSHA256),
                  !item.clipName.isEmpty else { throw StudioError("A rating in the bundle is out of range.") }
            hashes[item.clipName,default:[]].insert(item.clipSHA256)
        }
        for item in review.sweeps {
            guard ["left","right"].contains(item.side), unit(item.triggerGain), clip(item.clipSHA256),
                  !item.clipName.isEmpty, !item.effectType.isEmpty, item.designedResistance.count == 10,
                  item.designedResistance.allSatisfy({ unit($0) }),
                  (1...maximumSamples).contains(item.samples.count),
                  item.samples.allSatisfy({ $0.time.isFinite && $0.time >= 0 && unit($0.armPosition,$0.value) }),
                  zip(item.samples,item.samples.dropFirst()).allSatisfy({ $0.time <= $1.time })
            else { throw StudioError("A trigger sweep in the bundle is out of range.") }
            hashes[item.clipName,default:[]].insert(item.clipSHA256)
        }
        for item in review.comparisons {
            guard ["same","different","only one works"].contains(item.verdict), clip(item.clipSHA256),
                  !item.clipName.isEmpty, !item.row.isEmpty else {
                throw StudioError("A side-by-side note in the bundle is out of range.")
            }
            hashes[item.clipName,default:[]].insert(item.clipSHA256)
        }
        guard Set(studio.clipHashes.keys) == Set(hashes.keys),
              studio.clipHashes.allSatisfy({ hashes[$0.key]?.contains($0.value) == true }) else {
            throw StudioError("The manifest's clip hashes do not match the ratings and sweeps.")
        }
    }

    // MARK: Bench records

    /// A stable identifier for one phone model and controller model. It is
    /// derived from those two names only, so no device identifier is stored.
    private static func setup(_ model: String, _ controller: String) throws -> UUID {
        var bytes = Array(SHA256.hash(data:Data("\(format)\n\(model)\n\(controller)".utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0f | 0x80
        bytes[8] = bytes[8] & 0x3f | 0x80
        let digits = bytes.map { String(format:"%02x",$0) }.joined()
        var text = ""
        for (i,digit) in digits.enumerated() {
            if [8,12,16,20].contains(i) { text += "-" }
            text.append(digit)
        }
        guard let id = UUID(uuidString:text) else { throw StudioError("Unable to name the review setup.") }
        return id
    }

    static func records(_ review: Review) throws -> [StudioBench.Record] {
        let manifest = review.manifest
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let date = formatter.string(from:manifest.createdAt)
        let configuration = "\(manifest.app.name) \(manifest.app.version) (\(manifest.app.build))"
        var rows = [StudioBench.Record](), names = [String:Int]()
        func add(_ kind: String, _ field: String, _ scope: String, _ value: Double, _ unit: String,
                 better: String = "higher", controller: String, hash: String) throws {
            let machine = try StudioBench.Machine(id:setup(manifest.device.model,controller),model:manifest.device.model,
                chip:controller,memory:0,os:"iOS "+manifest.device.systemVersion,configuration:configuration)
            let row = StudioBench.Record(runID:manifest.captureId,format:"studio.bench",schemaVersion:1,tool:Studio.cli,
                toolVersion:Studio.version,gitCommit:"unknown",dirty:true,date:date,machine:machine,gate:gate,
                metric:"haptic.review.\(kind).\(field)[\(scope)]",value:value,unit:unit,better:better,
                item:"haptic-preview",threshold:nil,seed:0,hash:hash.isEmpty ? nil : hash)
            try row.validate()
            rows.append(row)
        }
        /// A second record of the same clip in one bundle gets a number, so every record keeps its own name.
        func scope(_ kind: String, _ parts: [String]) -> String {
            let name = parts.joined(separator:", ")
            let count = (names[kind+"\n"+name] ?? 0)+1
            names[kind+"\n"+name] = count
            return count == 1 ? name : name+", \(count)"
        }
        for file in manifest.files {
            try add("file","bytes",file.path,Double(file.bytes),"bytes",better:"exact",
                    controller:manifest.studio.controllerModel,hash:file.sha256)
        }
        for item in review.ratings.sorted(by: { ($0.ratedAt,$0.id.uuidString) < ($1.ratedAt,$1.id.uuidString) }) {
            let name = scope("rating",[item.clipName,item.mode])
            let gain = item.mode == "trigger" ? item.triggerGain : item.hapticGain
            for (field,value,unit) in [("felt",item.felt ? 1.0 : 0,"felt"),("strength",Double(item.strength),"rating"),
                                       ("match",Double(item.match),"rating"),("gain",gain,"gain")] {
                try add("rating",field,name,value,unit,controller:item.controllerModel,hash:item.clipSHA256)
            }
        }
        for item in review.sweeps.sorted(by: { ($0.startedAt,$0.id.uuidString) < ($1.startedAt,$1.id.uuidString) }) {
            let name = scope("sweep",[item.clipName,item.side])
            let lag = item.samples.map { $0.value-$0.armPosition }.max() ?? 0
            let fields: [(String,Double,String)] = [
                ("samples",Double(item.samples.count),"samples"),("duration",item.spanSeconds,"s"),
                ("fingerTravel",item.samples.map(\.value).max() ?? 0,"travel"),
                ("armTravel",item.samples.map(\.armPosition).max() ?? 0,"travel"),("peakLag",max(0,lag),"travel"),
                ("designedPeak",item.designedResistance.max() ?? 0,"resistance"),("gain",item.triggerGain,"gain")]
            for (field,value,unit) in fields {
                try add("sweep",field,name,value,unit,controller:item.controllerModel,hash:item.clipSHA256)
            }
        }
        for item in review.comparisons.sorted(by: { ($0.recordedAt,$0.id.uuidString) < ($1.recordedAt,$1.id.uuidString) }) {
            let name = scope("sideBySide",[item.row,item.clipName])
            try add("sideBySide","same",name,item.verdict == "same" ? 1 : 0,"verdict",
                    controller:manifest.studio.controllerModel,hash:item.clipSHA256)
            try add("sideBySide","bothWork",name,item.verdict == "only one works" ? 0 : 1,"verdict",
                    controller:manifest.studio.controllerModel,hash:item.clipSHA256)
        }
        return rows
    }

    // MARK: Storing

    /// The app can select the review itself as the history folder. A CLI path
    /// or an existing .bench symlink can also point at a nested review folder.
    /// Check the real ancestors before creating anything, then keep using the
    /// checked directory descriptor so a retargeted alias cannot redirect us.
    private static func openHistory(_ url: URL, outside bundle: stat) throws -> Int32 {
        let invalid = StudioError("Cannot open the history for appending.")
        let filename = url.lastPathComponent
        guard !url.hasDirectoryPath, !url.path.utf8.contains(0), !filename.contains("/") else { throw invalid }
        let flags = O_DIRECTORY | O_CLOEXEC | O_RDONLY
        var parent = url.deletingLastPathComponent(), missing = [String]()
        var directory = open(parent.path, flags)
        while directory < 0 {
            guard errno == ENOENT, parent.pathComponents.count > 1 else { throw invalid }
            let name = parent.lastPathComponent
            guard name != ".", name != "..", !name.contains("/") else { throw invalid }
            missing.append(name)
            parent.deleteLastPathComponent()
            directory = open(parent.path, flags)
        }
        defer { close(directory) }
        try checkHistoryDirectory(directory, outside: bundle)
        for name in missing.reversed() {
            guard mkdirat(directory, name, 0o755) == 0 || errno == EEXIST else { throw invalid }
            let child = openat(directory, name, flags | O_NOFOLLOW)
            guard child >= 0 else { throw invalid }
            close(directory)
            directory = child
        }
        return openat(directory, filename, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
    }

    private static func checkHistoryDirectory(_ directory: Int32, outside bundle: stat) throws {
        let invalid = StudioError("Cannot open the history for appending.")
        var current = stat()
        guard fstat(directory, &current) == 0 else { throw invalid }
        var ancestor = ".."
        while true {
            guard current.st_dev != bundle.st_dev || current.st_ino != bundle.st_ino else {
                throw StudioError(String(localized: "Choose a history folder outside the review bundle."))
            }
            var next = stat()
            guard fstatat(directory, ancestor, &next, 0) == 0 else { throw invalid }
            if next.st_dev == current.st_dev && next.st_ino == current.st_ino { break }
            current = next
            ancestor += "/.."
        }
    }

    /// The file or its parent can move while we wait for another importer
    /// or validate its records. Reopen the live parent without creating it.
    private static func checkLockedHistory(_ descriptor: Int32, at url: URL, outside bundle: stat) throws {
        let invalid = StudioError("Expected a regular, writable history file.")
        let directory = open(url.deletingLastPathComponent().path, O_DIRECTORY | O_CLOEXEC | O_RDONLY)
        guard directory >= 0 else { throw invalid }
        defer { close(directory) }
        try checkHistoryDirectory(directory, outside: bundle)
        var actual = stat(), target = stat()
        guard fstatat(directory, url.lastPathComponent, &target, AT_SYMLINK_NOFOLLOW) == 0,
              fstat(descriptor, &actual) == 0, actual.st_mode & S_IFMT == S_IFREG, actual.st_nlink == 1,
              target.st_dev == actual.st_dev, target.st_ino == actual.st_ino else { throw invalid }
    }

    /// Appends to a history after checking what it already holds. A bundle is stored once.
    private static func append(_ rows: [StudioBench.Record], to url: URL, outside bundle: stat) throws {
        guard url.isFileURL, url.pathExtension == "jsonl" else { throw StudioError("Choose a .jsonl history file.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        var data = Data()
        for row in rows {
            data.append(try encoder.encode(row))
            data.append(10)
        }
        let descriptor = try openHistory(url, outside: bundle)
        guard descriptor >= 0 else { throw StudioError("Cannot open the history for appending.") }
        let file = FileHandle(fileDescriptor:descriptor,closeOnDealloc:false)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(descriptor,&metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1,
              flock(descriptor,LOCK_EX) == 0 else { throw StudioError("Expected a regular, writable history file.") }
        let old = try file.readToEnd() ?? Data()
        if !old.isEmpty {
            guard old.last == 10 else { throw StudioError("History ends with an incomplete record. Original file preserved.") }
            let run = rows.first?.runID
            guard try !StudioBench.read(old).contains(where: { $0.runID == run }) else {
                throw StudioError("This review is already in the history.")
            }
        }
        try file.seekToEnd()
        try checkLockedHistory(descriptor, at: url, outside: bundle)
        do {
            try file.write(contentsOf:data)
            try file.synchronize()
        } catch {
            try? file.truncate(atOffset:UInt64(old.count))
            throw error
        }
    }

    /// Checks `bundle` and appends its records to `history`. Nothing is written when any check fails.
    public static func importBundle(_ bundle: URL, history: URL) throws -> Imported {
        let source = try directoryInfo(bundle)
        let review = try read(bundle)
        let rows = try records(review)
        let checked = try directoryInfo(bundle)
        guard source.st_dev == checked.st_dev, source.st_ino == checked.st_ino else {
            throw StudioError(String(localized: "The review folder changed during import."))
        }
        try append(rows,to:history,outside:source)
        return Imported(captureID:review.manifest.captureId,ratings:review.ratings.count,sweeps:review.sweeps.count,
                        comparisons:review.comparisons.count,records:rows.count,history:history)
    }

    public static func run(_ arguments: [String]) throws -> String {
        guard arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--out"),
              let bundle = arguments.first, !bundle.hasPrefix("--") else { throw StudioError(usage) }
        let history = URL(fileURLWithPath:arguments.count == 3 ? arguments[2] : ".bench/history.jsonl")
        let result = try importBundle(URL(fileURLWithPath:bundle),history:history)
        return """
        \(result.records) records · \(history.path)
        \(result.ratings) ratings, \(result.sweeps) trigger sweeps, \(result.comparisons) side-by-side notes · gate \(gate)
        Notes from one setup. No calibration result and no project changes.
        """
    }
}
