import AppKit
import UniformTypeIdentifiers
import StudioKit

/// File > Import Device Review…: stores a review bundle from the Haptic
/// Preview iPhone app as benchmark records. It reads two local folders and
/// never starts a controller or a network connection.
@MainActor enum DeviceReviewImport {
    static func choose() {
        let source = NSOpenPanel()
        // A review is a folder bundle; it is a single item once its type is known to Finder.
        source.canChooseFiles = true
        source.canChooseDirectories = true
        source.allowsMultipleSelection = false
        source.treatsFilePackagesAsDirectories = false
        source.allowedContentTypes = [UTType(importedAs:DeviceReview.format)]
        source.message = String(localized:"Choose a review exported by Haptic Preview on iPhone.")
        source.prompt = String(localized:"Choose")
        guard source.runModal() == .OK, let bundle = source.url else { return }
        let target = NSOpenPanel()
        target.canChooseFiles = false
        target.canChooseDirectories = true
        target.canCreateDirectories = true
        target.message = String(localized:"Choose the folder that keeps your benchmark history. The review is added to .bench/history.jsonl inside it.")
        target.prompt = String(localized:"Import")
        guard target.runModal() == .OK, let folder = target.url else { return }
        let history = folder.appendingPathComponent(".bench/history.jsonl")
        Task {
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    try DeviceReview.importBundle(bundle,history:history)
                }.value
                let alert = NSAlert()
                alert.messageText = String(localized:"Review imported")
                alert.informativeText = String(localized:"Added \(result.records) records from \(result.ratings) ratings and \(result.sweeps) trigger sweeps. They are notes from one setup, not calibration results.")
                alert.runModal()
            } catch { NSAlert(error:error).runModal() }
        }
    }
}
