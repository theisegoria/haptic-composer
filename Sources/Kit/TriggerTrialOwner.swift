import Foundation

/// A buffered analogue sample. Device timestamps are comparable only to one
/// another. The platform's reported age is a lower bound, in seconds.
public struct TriggerSignal: Sendable {
    public let position, timestamp, age: Double

    public init(position:Double,timestamp:Double,age:Double) {
        self.position = position
        self.timestamp = timestamp
        self.age = age
    }
}

/// A single queue consumer. Start must refuse an occupied input stream and
/// leave it unchanged on failure. End restores the previous queue settings.
@MainActor public protocol BufferedTriggerPort: TriggerPort {
    func beginInput(capacity:Int,notify:@escaping @Sendable () -> Void) throws
    func nextInput() -> TriggerSignal?
    var ownsInput: Bool { get }
    func endInput()
}

/// One instance shared by all editor windows. The watchdog and input callbacks
/// check session identity before accessing a device, including after reconnect.
@MainActor public final class TriggerTrialOwner {
    public nonisolated static let capacity = 64
    public static let resetWindowMS: UInt64 = 250
    public private(set) var active: TriggerTrial?
    private var source: (any BufferedTriggerPort)?
    private var permitted: (@MainActor () -> Bool)?
    private var watchdog: Task<Void,Never>?
    private var firstStamp: Double?
    private var previousStamp: Double?
    private var origin: UInt64 = 0
    private let time: @MainActor () -> UInt64
    private let automatic: Bool

    public init() {
        time = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
        automatic = true
    }

    /// Tests advance a deterministic clock and pump explicitly.
    init(time:@escaping @MainActor () -> UInt64) {
        self.time = time
        automatic = false
    }

    private var elapsed: UInt64 {
        let value = time()
        return value < origin ? 0 : value-origin
    }

    public func start(action:PressAction,materials:[SurfacePreset],gain:Double,
                      port:any BufferedTriggerPort,
                      whileActive:@escaping @MainActor () -> Bool) throws -> TriggerTrial {
        guard active == nil,whileActive() else { throw StudioError("A controller is busy or this window is inactive.") }
        let trial = try TriggerTrial(action:action,materials:materials,gain:gain,port:port)
        try port.beginInput(capacity:Self.capacity) { [weak self,weak trial] in
            Task { @MainActor in
                guard let self,let trial else { return }
                self.service(trial)
            }
        }
        // The pump may have changed hands or a press may have begun while arming.
        guard port.ownsInput,port.connected,port.ready,!port.feedbackObserved,
              (0...0.02).contains(port.position),whileActive() else {
            port.endInput()
            throw StudioError("Release the right trigger and check controller ownership before starting.")
        }
        firstStamp = nil
        previousStamp = nil
        permitted = whileActive
        source = port
        origin = time()
        trial.useBufferedInput()
        active = trial
        if automatic {
            watchdog = Task { @MainActor [weak self,weak trial] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(8)) } catch { return }
                    guard let self,let trial,self.active === trial else { return }
                    self.service(trial)
                }
            }
        }
        return trial
    }

    /// Explicit stop and all lifecycle exits release the callback immediately.
    /// Only an active window can keep a brief, read-only reset observation.
    public func stop(_ trial:TriggerTrial,reason:TriggerTrial.End = .stopped) {
        guard active === trial else { return }
        let now = elapsed
        if trial.report.ended == nil {
            trial.finish(reason,milliseconds:now)
        }
        endInput()
        if reason == .stopped || reason == .timeout {
            if trial.report.feedbackRequests > 0, permitted?() == true, now >= trial.report.elapsedMS,
               now-trial.report.elapsedMS < Self.resetWindowMS {
                trial.observeReset(at:now,complete:false)
                if trial.report.resetCheck == .waiting { return }
            }
        }
        release(trial,at:now,disconnected:reason == .disconnected)
    }

    private func endInput() {
        let input = source
        source = nil
        input?.endInput()
    }

    private func release(_ trial:TriggerTrial,at now:UInt64,disconnected:Bool = false) {
        guard active === trial else { return }
        if !disconnected { trial.observeReset(at:now,complete:true) }
        else { trial.noteDisconnection() }
        watchdog?.cancel()
        watchdog = nil
        permitted = nil
        active = nil
    }

    func service(_ trial:TriggerTrial) {
        guard active === trial else { return }
        let now = elapsed
        guard permitted?() == true else { stop(trial,reason:.inactive); return }
        guard let port = source else {
            let end = trial.report.elapsedMS
            if now < end || now-end >= Self.resetWindowMS { release(trial,at:now) }
            else {
                trial.observeReset(at:now,complete:false)
                if trial.report.resetCheck == .disconnected { release(trial,at:now,disconnected:true) }
            }
            return
        }
        guard port.connected else { stop(trial,reason:.disconnected); return }
        guard port.ownsInput else { stop(trial,reason:.ownershipLost); return }
        // A full queue might already have thrown away its oldest edge. Never
        // replay this partial sequence into the trigger.
        var batch = [TriggerSignal]()
        while batch.count < Self.capacity,let event = port.nextInput() { batch.append(event) }
        trial.recordBatch(batch.count)
        guard batch.count < Self.capacity else { stop(trial,reason:.queueFull); return }
        // Validate the entire burst before any edge can arm resistance. Compact
        // changes in place so the watchdog needs no second queue allocation.
        var travel = trial.travel
        var first = firstStamp, previous = previousStamp
        var changes = 0
        for index in batch.indices {
            let event = batch[index]
            let position = event.position
            guard (0...1).contains(position) else { stop(trial,reason:.invalidInput); return }
            // A snapshot can describe another button. Its R2 timestamp may
            // legitimately be old when the trigger value has not changed.
            let next = position <= 0.02 ? 0 : position
            if next == travel { continue }
            guard event.timestamp.isFinite,event.age.isFinite,event.age >= 0,
                  previous.map({ event.timestamp >= $0 }) ?? true else {
                stop(trial,reason:.invalidInput)
                return
            }
            guard event.age <= Double(TriggerTrial.maximumGapMS)/1000 else {
                stop(trial,reason:.staleInput)
                return
            }
            let delta = (event.timestamp-(first ?? event.timestamp))*1000
            guard delta.isFinite else { stop(trial,reason:.invalidInput); return }
            if first == nil { first = event.timestamp }
            previous = event.timestamp
            travel = next
            batch[changes] = event
            changes += 1
        }
        // The window can lose focus or the pump its reservation during the drain.
        guard active === trial, source != nil else { return }
        guard permitted?() == true else { stop(trial,reason:.inactive); return }
        guard port.connected else { stop(trial,reason:.disconnected); return }
        guard port.ownsInput else { stop(trial,reason:.ownershipLost); return }
        if changes > 0, let first {
            firstStamp = first
            previousStamp = previous
            for event in batch.prefix(changes) {
                // Use current host time for rate limiting, never backdate physical
                // commands to the older controller event timestamp.
                trial.sample(milliseconds:elapsed,position:event.position,source:.buffered,
                             inputElapsedMS:(event.timestamp-first)*1000,reportedAgeMS:event.age*1000)
                if let reason = trial.report.ended { stop(trial,reason:reason); return }
            }
        } else {
            // The watchdog also advances latched off reports without new input.
            // A live-value recovery is marked separately in the saved trace.
            trial.sample(milliseconds:elapsed,position:port.position,source:.recovery)
            if let reason = trial.report.ended { stop(trial,reason:reason) }
        }
    }
}
