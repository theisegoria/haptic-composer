import Foundation
import HapticRuntime

/// One-shot, interleaved actuator data. No device access or driver dependency.
public struct ControllerStream: Sendable {
    public static let rate = Int(HC_RATE)
    public static let reportFrames = Int(HC_REPORT_FRAMES)
    public static let reportPeriodUS = 1_000_000 * Double(reportFrames) / Double(rate)
    public static let channels = 2
    public let frameCount: Int
    public var duration: Double { Double(frameCount) / Double(Self.rate) }

    private let samples: [Float]
    private var cursor = 0
    private var queued = 0

    public init(project: Project) throws {
        let bake = try Bake(project)
        guard bake.frames > 0, bake.samples.count == bake.frames * Self.channels,
              bake.samples.allSatisfy({ $0 != .min }) else { throw StudioError("Invalid stereo actuator stream.") }
        guard bake.samples.contains(where: { $0 != 0 }) else {
            throw StudioError("The bench is silent. Check the contact and bus gains.")
        }
        frameCount = bake.frames
        // The SDK resampler holds a small tail. Pad to a whole report plus two silent
        // reports so even a 5 ms contact clears the 64-frame stream prefill.
        let n = Self.reportFrames
        let padded = ((frameCount+n-1)/n + 2) * n
        samples = bake.samples.map { Float($0)/127 } + Array(repeating: 0, count: (padded-frameCount)*2)
    }

    public enum Step: Sendable, Equatable { case queued, waiting, drained }

    /// Invoke from one producer. The sink returns *output* frames queued, never input consumed.
    /// A downstream filter can retain a few samples on the first write. Replaying them
    /// as a partial input write would duplicate the start of the pattern.
    public mutating func advance(running: Bool, bufferedMS: Double, periodUS: Double,
                                 write: (UnsafeBufferPointer<Float>) throws -> Int) throws -> Step {
        guard running else { throw StudioError("The controller stream stopped.") }
        guard abs(periodUS - Self.reportPeriodUS) < 10, (0...1000).contains(bufferedMS) else {
            throw StudioError("Expected a 32-frame controller report at 3 kHz. Check the CTactile version.")
        }
        if cursor == samples.count / Self.channels {
            guard queued >= frameCount else { throw StudioError("The controller did not accept the full bench.") }
            return bufferedMS == 0 ? .drained : .waiting
        }
        guard bufferedMS <= 40 else { return .waiting }
        let n = min(4 * Self.reportFrames, samples.count / Self.channels - cursor)
        let accepted = try samples.withUnsafeBufferPointer { buffer in
            let start = cursor * Self.channels
            return try write(UnsafeBufferPointer(rebasing: buffer[start..<(start + n * Self.channels)]))
        }
        let minimum = cursor == 0 ? n - Self.reportFrames : n
        guard (minimum...n).contains(accepted) else {
            throw StudioError("CTactile queued \(accepted) frames from a \(n)-frame block. Playback stopped.")
        }
        cursor += n
        queued += accepted
        return .queued
    }
}
