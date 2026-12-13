import StudioKit

enum Workspace {
    static let subtitle = "Material response"
    static let section = "Event and mix"
    static let details = "Save a timed pattern for Tactile. Use the CLI to bake an indexed library."
    static let animated = true
}

/// Coordinate the native trigger trial and the optional SDK player across windows.
@MainActor enum ControllerUse {
    static let trials = TriggerTrialOwner()
    static var testingTrigger: Bool { trials.active != nil }
    static var busy: Bool {
        #if HC_ENABLE_CTACTILE
        return testingTrigger || ControllerPlayback.shared.owner != nil
        #else
        return testingTrigger
        #endif
    }
}

#if HC_ENABLE_CTACTILE
import CTactile
import SwiftUI

/// This panel is compiled only when the builder supplies the public SDK.
struct ControllerPanel: View {
    let project: Project
    @State private var owner = UUID()
    @Environment(\.scenePhase) private var phase
    private let output = ControllerPlayback.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let active = output.owner == owner
            Button(LocalizedStringKey(active ? "Stop DualSense" : "Play on DualSense"),
                   systemImage: active ? "stop.fill" : "gamecontroller") {
                if active { output.stop(owner) }
                else { output.play(project, owner: owner) }
            }
            .disabled(output.owner != nil && !active)
            .help("Play this complete bench once on the first connected Bluetooth DualSense. No trigger changes.")
            Text(LocalizedStringKey(output.status)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Experimental Bluetooth output · 3 kHz stereo")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .onChange(of: project) { output.stop(owner) }
        .onChange(of: phase) { if phase == .background { output.stop(owner) } }
        .onDisappear { output.stop(owner) }
    }
}

@MainActor @Observable private final class ControllerPlayback {
    static let shared = ControllerPlayback()
    private(set) var owner: UUID?
    private(set) var status = "Ready. Controller discovery starts only when you press Play on DualSense."
    private var worker: Task<Void, Never>?

    func stop(_ token: UUID) {
        guard owner == token else { return }
        status = "Stopping…"
        worker?.cancel()
    }

    func play(_ project: Project, owner token: UUID) {
        guard owner == nil else { return }
        guard !ControllerUse.testingTrigger else {
            status = "Stop the current controller test first."
            return
        }
        let abi = tactile_abi_version()
        guard abi >> 16 == UInt32(TACTILE_ABI_VERSION_MAJOR), abi & 0xffff >= 5 else {
            status = "CTactile ABI 0.5 or a compatible update is required."
            return
        }
        if tactile_permission_status() == Int32(TACTILE_PERMISSION_NOT_DETERMINED.rawValue) {
            _ = tactile_permission_request()
        }
        guard tactile_permission_status() == Int32(TACTILE_PERMISSION_GRANTED.rawValue) else {
            status = "Allow Input Monitoring for Haptic Composer in System Settings, then reopen the app."
            return
        }
        owner = token
        status = "Preparing the bench and finding a Bluetooth DualSense…"
        worker = Task.detached(priority: .userInitiated) {
            let message: String
            do {
                message = try await ControllerDevice.play(project) { text in
                    await MainActor.run { ControllerPlayback.shared.status = text }
                }
            } catch is CancellationError {
                message = "Stopped."
            } catch {
                message = error.localizedDescription
            }
            await MainActor.run {
                let session = ControllerPlayback.shared
                session.worker = nil
                session.owner = nil
                session.status = message
            }
        }
    }
}

private enum ControllerDevice {
    private static func check(_ code: Int32) throws {
        if code < 0 { throw StudioError("CTactile: " + String(cString: tactile_result_string(code))) }
    }

    private static func connectedController(_ context: OpaquePointer) async throws -> OpaquePointer {
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: .seconds(3))
        var unsupported = false
        while clock.now < until {
            try Task.checkCancellation()
            let count = tactile_context_controller_count(context)
            try check(count)
            for i in 0..<count {
                var handle: OpaquePointer?
                guard tactile_context_get_controller(context, i, &handle) == 0, let handle else { continue }
                var info = tactile_controller_info()
                info.struct_size = UInt32(MemoryLayout<tactile_controller_info>.size)
                if tactile_controller_get_info(handle, &info) == 0, info.connected == 1 {
                    let validModel = (info.model == Int32(TACTILE_MODEL_DUALSENSE.rawValue)
                                      && info.product_id == UInt16(TACTILE_PRODUCT_ID_DUALSENSE)) ||
                                     (info.model == Int32(TACTILE_MODEL_DUALSENSE_EDGE.rawValue)
                                      && info.product_id == UInt16(TACTILE_PRODUCT_ID_DUALSENSE_EDGE))
                    if validModel, info.vendor_id == UInt16(TACTILE_VENDOR_ID_SONY),
                       info.transport == Int32(TACTILE_TRANSPORT_BLUETOOTH.rawValue),
                       info.capabilities & UInt32(TACTILE_CAP_HID_HAPTICS) != 0 {
                        return handle
                    }
                    unsupported = true
                }
                tactile_controller_release(handle)
            }
            try await Task.sleep(for: .milliseconds(70))
        }
        throw StudioError(unsupported
            ? "This controller or transport does not support Bluetooth haptic streaming."
            : "Connect a DualSense by Bluetooth and try again.")
    }

    private static func metrics(_ pad: OpaquePointer) throws -> tactile_haptics_metrics {
        var m = tactile_haptics_metrics()
        m.struct_size = UInt32(MemoryLayout<tactile_haptics_metrics>.size)
        try check(tactile_haptics_get_metrics(pad, &m))
        try check(tactile_controller_last_error(pad))
        return m
    }

    static func play(_ project: Project, progress: @Sendable (String) async -> Void) async throws -> String {
        var stream = try ControllerStream(project: project)
        try Task.checkCancellation()
        var options = tactile_options()
        options.struct_size = UInt32(MemoryLayout<tactile_options>.size)
        options.mode = Int32(TACTILE_MODE_SHARED.rawValue)
        var connection: OpaquePointer?
        try check(tactile_context_create(&options, &connection))
        guard let context = connection else { throw StudioError("Could not create a CTactile context.") }
        defer { tactile_context_destroy(context) }
        let pad = try await connectedController(context)
        defer { tactile_controller_release(pad) }
        try Task.checkCancellation()
        try check(tactile_haptics_start(pad))
        defer { _ = tactile_haptics_stop(pad) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(stream.duration + 3))
        var announced = false
        while clock.now < deadline {
            try Task.checkCancellation()
            let m = try metrics(pad)
            let step = try stream.advance(running: m.running != 0, bufferedMS: m.buffered_ms,
                                          periodUS: m.report_period_us) { samples in
                let frames = Int32(samples.count / ControllerStream.channels)
                let n = tactile_haptics_write_pcm(pad, samples.baseAddress, frames,
                                                   Int32(ControllerStream.channels), Double(ControllerStream.rate))
                try check(n)
                return Int(n)
            }
            switch step {
            case .queued:
                if !announced {
                    announced = true
                    await progress(String(format: NSLocalizedString("Playing %.2f s on DualSense…",comment:"Controller progress"), stream.duration))
                }
            case .waiting:
                try await Task.sleep(for: .milliseconds(5))
            case .drained:
                // Let the last two reports leave the SDK before requesting neutral output.
                try await Task.sleep(for: .milliseconds(24))
                let end = try metrics(pad)
                guard end.reports_sent > 0 else { throw StudioError("The driver reported no sent packets.") }
                return String(format:NSLocalizedString("%lld reports sent · %lld dropped · %lld underruns",comment:"Bluetooth result"),Int64(end.reports_sent),Int64(end.reports_dropped),Int64(end.underrun_ticks))
            }
        }
        throw StudioError("The controller stream did not drain. Playback stopped.")
    }
}
#endif
