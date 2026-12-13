import SwiftUI
import GameController
import StudioKit
import UniformTypeIdentifiers

@MainActor private final class DualSensePort: TriggerPort, Identifiable {
    let controller: GCController
    private let trigger: GCDualSenseAdaptiveTrigger

    init?(_ controller: GCController) {
        guard let gamepad = controller.extendedGamepad as? GCDualSenseGamepad else { return nil }
        self.controller = controller
        trigger = gamepad.rightTrigger
    }

    var product: String { controller.productCategory }
    var connected: Bool {
        GCController.controllers().contains { $0 === controller }
            && (controller.extendedGamepad as? GCDualSenseGamepad)?.rightTrigger === trigger
    }
    var position: Double { Double(trigger.value) }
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
    let action: PressAction
    let materials: [SurfacePreset]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appearsActive) private var active
    @State private var ports = [DualSensePort]()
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
    private var choice: DualSensePort? { ports.first { $0.id == selected } }
    private var running: Bool { worker != nil }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label("Right trigger test",systemImage:"gamecontroller").font(.title2.bold())
            Text("Release R2 before starting. Squeeze and release during the 12-second test. Stop at any time. Only resistance is sent.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Group {
                HStack {
                    if ports.isEmpty {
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
                    Button("Refresh",systemImage:"arrow.clockwise",action:refresh)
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
                        if summary.observedFeedback { Label("Feedback mode observed",systemImage:"checkmark.circle") }
                        else { Text("Feedback mode not observed").foregroundStyle(.secondary) }
                        if let end = summary.ended {
                            Text(reason(end)).fontWeight(.medium)
                            if summary.feedbackRequests > 0 {
                                Text("Reset requested. Check that the trigger released.").foregroundStyle(.secondary)
                            }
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
                    Button("Stop test",systemImage:"stop.fill") { stop(.stopped) }
                        .keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    if summary?.ended != nil { Button("Save last test…",action:save) }
                    Spacer()
                    Button("Start 12-second test",action:start)
                        .buttonStyle(.borderedProminent).disabled(choice == nil || !active)
                }
            }
        }
        .padding(24).frame(width:480)
        .onAppear(perform:refresh)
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
            if let device = note.object as? GCController, device === choice?.controller { stop(.disconnected) }
            if !running { refresh() }
        }
    }

    private func reason(_ end: TriggerTrial.End) -> LocalizedStringKey {
        switch end {
        case .stopped: "Test stopped"
        case .timeout: "Test finished"
        case .inactive: "Stopped when the window became inactive"
        case .disconnected: "Controller disconnected"
        case .interrupted: "Stopped after a gap in input sampling"
        case .invalidInput: "Stopped after invalid controller input"
        case .settingsChanged: "Stopped because the press settings changed"
        }
    }

    private func refresh() {
        guard !running else { return }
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
            let trial = try TriggerTrial(action:action,materials:materials,gain:gain,port:choice)
            ControllerUse.testingTrigger = true
            activeWindow = ObjectIdentifier(window)
            session = trial
            position = 0
            progress = 0
            saved = nil
            failure = nil
            summary = trial.report
            let origin = DispatchTime.now().uptimeNanoseconds
            worker = Task { @MainActor in
                var last: UInt64 = 0
                while !Task.isCancelled && session === trial {
                    let now = (DispatchTime.now().uptimeNanoseconds-origin)/1_000_000
                    guard active, NSApp.isActive else { stop(.inactive); return }
                    trial.tick(milliseconds:now)
                    if let end = trial.report.ended { stop(end); return }
                    if now-last >= 40 {
                        position = trial.travel
                        progress = Double(now)/Double(TriggerTrial.durationMS)
                        summary = trial.report
                        last = now
                    }
                    do { try await Task.sleep(for:.milliseconds(8)) } catch { return }
                }
            }
        } catch { failure = error.localizedDescription }
    }

    private func stop(_ end: TriggerTrial.End) {
        guard let session, running else { return }
        worker?.cancel()
        worker = nil
        activeWindow = nil
        session.finish(end)
        ControllerUse.testingTrigger = false
        summary = session.report
        position = session.travel
    }

    private func save() {
        guard let session, !running else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Right-trigger.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try session.encodedReport().write(to:url,options:.atomic)
            failure = nil
            saved = url
        } catch { failure = error.localizedDescription }
    }
}
