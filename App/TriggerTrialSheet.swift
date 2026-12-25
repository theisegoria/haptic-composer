import SwiftUI
import GameController
import StudioKit
import UniformTypeIdentifiers

@MainActor private final class DualSensePort: BufferedTriggerPort, Identifiable {
    let controller: GCController
    private let trigger: GCDualSenseAdaptiveTrigger
    private let input: GCControllerLiveInput
    private var installed = false
    private var queueLimit = 0

    init?(_ controller: GCController) {
        guard let gamepad = controller.extendedGamepad as? GCDualSenseGamepad else { return nil }
        self.controller = controller
        trigger = gamepad.rightTrigger
        input = controller.input
    }

    var product: String { controller.productCategory }
    var connected: Bool {
        GCController.controllers().contains { $0 === controller }
            && (controller.extendedGamepad as? GCDualSenseGamepad)?.rightTrigger === trigger
    }
    var position: Double {
        guard let r2 = input.buttons[.rightTrigger] else { return .nan }
        return Double(r2.pressedInput.value)
    }

    var ownsInput: Bool {
        installed && controller.input === input && input.inputStateQueueDepth == queueLimit
            && input.inputStateAvailableHandler != nil
    }

    func beginInput(capacity:Int,notify:@escaping @Sendable () -> Void) throws {
        guard !installed, input.inputStateAvailableHandler == nil, input.inputStateQueueDepth == 1,
              let r2 = input.buttons[.rightTrigger],r2.pressedInput.isAnalog else {
            throw StudioError(String(localized:"The controller input queue is busy or analogue R2 is unavailable."))
        }
        // Leave existing handlers and non-default queue settings alone. Discard
        // the one idle snapshot, so holding R2 before Start cannot arm output.
        _ = input.nextInputState()
        input.inputStateQueueDepth = capacity
        guard input.inputStateQueueDepth == capacity else {
            input.inputStateQueueDepth = 1
            throw StudioError(String(localized:"Could not reserve the controller input queue."))
        }
        installed = true
        queueLimit = capacity
        input.inputStateAvailableHandler = { _ in notify() }
    }

    func nextInput() -> TriggerSignal? {
        guard let snapshot = input.nextInputState() else { return nil }
        guard let r2 = snapshot.buttons[.rightTrigger]?.pressedInput else {
            return TriggerSignal(position:.nan,timestamp:0,age:0)
        }
        return TriggerSignal(position:Double(r2.value),timestamp:r2.lastValueTimestamp,age:r2.lastValueLatency)
    }

    func endInput() {
        guard installed else { return }
        installed = false
        input.inputStateAvailableHandler = nil
        if input.inputStateQueueDepth == queueLimit { input.inputStateQueueDepth = 1 }
    }
    var feedbackObserved: Bool { trigger.mode == .feedback }
    var ready: Bool { trigger.mode == .off }

    func feedback(_ levels: [Float]) {
        guard levels.count == 10, levels.allSatisfy({ (0...1).contains($0) }) else { off(); return }
        let values = (levels[0],levels[1],levels[2],levels[3],levels[4],
                      levels[5],levels[6],levels[7],levels[8],levels[9])
        trigger.setModeFeedback(resistiveStrengths:.init(values:values))
    }

    func off() { trigger.setModeOff() }
}

struct TriggerTrialSheet: View {
    let document: StudioDocument
    let action: PressAction
    let materials: [SurfacePreset]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appearsActive) private var active
    @State private var ports = [DualSensePort]()
    @State private var checkedControllers = false
    @State private var selected: ObjectIdentifier?
    @State private var gain = 0.25
    @State private var session: TriggerTrial?
    @State private var worker: Task<Void,Never>?
    @State private var activeWindow: ObjectIdentifier?
    @State private var progress = 0.0
    @State private var position = 0.0
    @State private var summary: TriggerTrial.Report?
    @State private var failure: String?
    @State private var saved: URL?
    @State private var saving = false
    private var choice: DualSensePort? { ports.first { $0.id == selected } }
    private var running: Bool { worker != nil }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label("Right trigger test",systemImage:"gamecontroller").font(.title2.bold())
            Text("Release R2 before starting. Squeeze and release during the 12-second test. Stop at any time. Only resistance is sent.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Group {
                HStack {
                    if !checkedControllers {
                        Text("Check connected controllers to begin.").foregroundStyle(.secondary)
                        Spacer()
                    } else if ports.isEmpty {
                        Text("No compatible DualSense connected.").foregroundStyle(.secondary)
                        Spacer()
                    } else {
                        Picker("Controller",selection:$selected) {
                            if ports.count > 1 { Text("Choose a controller").tag(ObjectIdentifier?.none) }
                            ForEach(Array(ports.enumerated()),id:\.element.id) { i, port in
                                Text(verbatim:"\(i+1) · \(port.product)").tag(Optional(port.id))
                            }
                        }
                    }
                    Button(action:refresh) {
                        if checkedControllers { Label("Refresh",systemImage:"arrow.clockwise") }
                        else { Label("Check controllers",systemImage:"gamecontroller") }
                    }
                }
                HStack {
                    Slider(value:$gain,in:0.1...1,step:0.05) { Text("Resistance gain") }
                    Text(gain,format:.percent.precision(.fractionLength(0))).monospacedDigit().frame(width:56)
                }
            }.disabled(running)
            GroupBox {
                VStack(alignment:.leading,spacing:10) {
                    ProgressView(value:position) {
                        HStack {
                            Text("R2 travel")
                            Spacer()
                            Text(position,format:.percent.precision(.fractionLength(0)))
                        }
                    }
                    if let summary {
                        if summary.ended != nil {
                            Text("Last test").font(.caption.bold())
                            HStack {
                                Text(verbatim:summary.product)
                                Text(verbatim:summary.action.material)
                                Text(summary.gain, format:.percent.precision(.fractionLength(0)))
                                Spacer()
                                Text(summary.started,format:.dateTime.hour().minute().second())
                            }.font(.caption)
                        }
                        HStack {
                            Text("Profile requests")
                            Text(verbatim:String(summary.feedbackRequests))
                            Spacer()
                            Text("Yield events")
                            Text(verbatim:String(summary.fractures))
                        }
                        TriggerSignalSummary(report:summary)
                        if let end = summary.ended {
                            Text(end.displayedReason).fontWeight(.medium)
                        }
                    }
                    if running { ProgressView(value:progress).accessibilityLabel("Test duration") }
                }.monospacedDigit().frame(maxWidth:.infinity).padding(6)
            }
            Text("Feedback mode is reported by the controller. It does not measure force or confirm how the effect feels.")
                .font(.caption).foregroundStyle(.secondary)
            if let failure { Text(verbatim:failure).foregroundStyle(.orange).textSelection(.enabled) }
            if let saved { Text(verbatim:saved.lastPathComponent).font(.caption).textSelection(.enabled) }
            Divider()
            HStack {
                if running {
                    if summary?.resetCheck == .waiting {
                        ProgressView().controlSize(.small)
                        Text("Checking for off mode…")
                    } else {
                        Button("Stop test",systemImage:"stop.fill") { stop(.stopped) }
                            .keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    if summary?.ended != nil { Button("Save last test…",action:save) }
                    Spacer()
                    Button("Start 12-second test",action:start)
                        .buttonStyle(.borderedProminent).disabled(choice == nil || !active)
                }
            }.disabled(saving)
        }
        .padding(24).frame(width:480)
        .onDisappear { stop(.inactive) }
        .onChange(of:active) { if !active { stop(.inactive) } }
        .onChange(of:action) { stop(.settingsChanged) }
        .onChange(of:materials) { stop(.settingsChanged) }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { note in
            if let window = note.object as? NSWindow, ObjectIdentifier(window) == activeWindow { stop(.inactive) }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)) { _ in stop(.inactive) }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in stop(.inactive) }
        .onReceive(NotificationCenter.default.publisher(for:.GCControllerDidDisconnect)) { note in
            guard let device = note.object as? GCController else { return }
            if device === choice?.controller {
                stop(.disconnected)
                selected = nil
            }
            ports.removeAll { $0.controller === device }
        }
    }

    private func refresh() {
        guard !running else { return }
        checkedControllers = true
        ports = GCController.controllers().compactMap { DualSensePort($0) }
        selected = ports.count == 1 ? ports[0].id : nil
        failure = nil
    }

    private func start() {
        guard !running, active, let choice, let window = NSApp.keyWindow else { return }
        guard !ControllerUse.busy else {
            failure = String(localized:"Stop the current controller test first.")
            return
        }
        do {
            let trial = try ControllerUse.trials.start(action:action,materials:materials,gain:gain,port:choice) { [weak window] in
                NSApp.isActive && window?.isKeyWindow == true
            }
            activeWindow = ObjectIdentifier(window)
            session = trial
            position = 0
            progress = 0
            saved = nil
            failure = nil
            summary = trial.report
            // UI sampling is independent of queued input and the watchdog.
            worker = Task { @MainActor in
                while !Task.isCancelled && session === trial {
                    if !active { stop(.inactive); return }
                    update(trial)
                    if ControllerUse.trials.active !== trial { return }
                    do { try await Task.sleep(for:.milliseconds(40)) } catch { return }
                }
            }
        } catch { failure = error.localizedDescription }
    }

    private func update(_ trial:TriggerTrial) {
        guard session === trial else { return }
        summary = trial.report
        position = trial.travel
        progress = min(1,Double(trial.report.elapsedMS)/Double(TriggerTrial.durationMS))
        if ControllerUse.trials.active !== trial {
            worker?.cancel()
            worker = nil
            activeWindow = nil
        }
    }

    private func stop(_ end: TriggerTrial.End) {
        guard let session, running else { return }
        ControllerUse.trials.stop(session,reason:end)
        update(session)
    }

    private func save() {
        guard let session, !running, !saving else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Right-trigger.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saving = true
        saved = nil
        Task {
            defer { saving = false }
            do {
                let report = try session.encodedReport()
                try await Engine.writeEditorExport(to:url,document:{
                    (document.configuration?.fileURL,document.history)
                }) { staged in
                    try report.write(to:staged)
                }
                failure = nil
                saved = url
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct TriggerSignalSummary: View {
    let report: TriggerTrial.Report

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("Press / release")
                Text(verbatim:"\(report.pressedEdges) / \(report.releasedEdges)")
                Spacer()
                Text("Peak travel")
                Text(report.peakTravel,format:.percent.precision(.fractionLength(0)))
            }
            HStack {
                Text("Mode changes observed")
                Text(verbatim:"\(report.observedRequests) / \(report.requests.count)")
                Spacer()
                if let delay = report.requests.last?.observedAfterMS {
                    Text("Last change")
                    Text(verbatim:"\(delay) ms")
                } else if !report.requests.isEmpty {
                    Text("Awaiting change").foregroundStyle(.secondary)
                }
            }
            if report.resetCheck == .offTransition {
                Label("Off mode observed",systemImage:"checkmark.circle")
            } else if report.resetCheck == .unconfirmed || report.resetCheck == .disconnected {
                Label("Off mode unconfirmed. Check that R2 released.",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout).frame(maxWidth:.infinity,alignment:.leading)
    }
}

extension TriggerTrial.End {
    var displayedReason: LocalizedStringKey {
        switch self {
        case .stopped: "Test stopped"
        case .timeout: "Test finished"
        case .inactive: "Stopped when the window became inactive"
        case .disconnected: "Controller disconnected"
        case .interrupted: "Stopped after a gap in input sampling"
        case .invalidInput: "Stopped after invalid controller input"
        case .settingsChanged: "Stopped because the press settings changed"
        case .queueFull: "Stopped because input changes may have been lost"
        case .staleInput: "Stopped because trigger input was delayed"
        case .ownershipLost: "Controller input is no longer available"
        }
    }
}
