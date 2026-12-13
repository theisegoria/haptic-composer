import Foundation
import Testing
@testable import StudioKit

/// A monotonic test clock and a FIFO of R2 snapshots. No Game Controller import.
@MainActor private final class SignalFixture: BufferedTriggerPort {
    let product = "Simulated trigger"
    var connected = true, ready = true, feedbackObserved = false
    var position = 0.0
    var ownsInput = false, reserved = false, allowed = true, squeezeWhileArming = false
    var clock: UInt64 = 0
    var queue = [TriggerSignal]()
    var notify: (@Sendable () -> Void)?
    var output = [(UInt64,Bool)]()
    var starts = 0, ends = 0
    lazy var owner = TriggerTrialOwner(time:{ [weak self] in self?.clock ?? 0 })

    func beginInput(capacity:Int,notify:@escaping @Sendable () -> Void) throws {
        guard !reserved,!ownsInput else { throw StudioError("Busy") }
        starts += 1
        ownsInput = true
        self.notify = notify
        if squeezeWhileArming { position = 0.3 }
    }
    func nextInput() -> TriggerSignal? { queue.isEmpty ? nil : queue.removeFirst() }
    func endInput() {
        ends += 1
        ownsInput = false
        notify = nil
        queue.removeAll()
    }
    func feedback(_ strengths: [Float]) { output.append((clock,true)) }
    func off() { output.append((clock,false)) }
    func start(action:PressAction = PressAction(material:"wood")) throws -> TriggerTrial {
        try owner.start(action:action,materials:SurfacePreset.stock,gain:0.25,port:self) { [weak self] in
            self?.allowed == true
        }
    }
    func push(_ travel:Double,_ stamp:Double,age:Double = 0) {
        position = travel
        queue.append(TriggerSignal(position:travel,timestamp:stamp,age:age))
    }
    func service(_ trial:TriggerTrial,_ ms:UInt64) {
        clock = ms
        owner.service(trial)
    }
}

@MainActor @Test func queuedTriggerSeesSubTickChangesAndKeepsTheReportInterval() async throws {
    let mock = SignalFixture()
    let s = try mock.start()
    mock.push(0.3,100.001,age:0.006)
    mock.push(0,100.003,age:0.004)
    mock.push(0.4,100.005,age:0.002)
    mock.clock = 7
    // A single notification must drain the entire burst, including the release.
    mock.notify?()
    for _ in 0..<100 where s.report.inputs.isEmpty { await Task.yield() }
    #expect(s.report.pressedEdges == 2 && s.report.releasedEdges == 1)
    #expect(s.report.queueHighWater == 3 && s.report.inputs.count == 3)
    #expect(s.report.inputs.allSatisfy { $0.source == .buffered && $0.ms == 7 })
    let timestamps = s.report.inputs.compactMap(\.inputElapsedMS)
    #expect(timestamps.count == 3 && abs(timestamps[1]-2) < 0.00001 && abs(timestamps[2]-4) < 0.00001)
    #expect(s.report.inputs.map(\.reportedAgeMS) == [6,4,2])
    mock.service(s,56)
    mock.service(s,57)
    mock.service(s,106)
    mock.service(s,107)
    #expect(mock.output.map(\.0) == [7,57,107])
    #expect(mock.output.map(\.1) == [true,false,true])
    mock.owner.stop(s)
    #expect(mock.ends == 1 && mock.notify == nil && mock.output.map(\.1) == [true,false,true,false])
    #expect(s.report.resetCheck == .waiting)
    #expect(throws:StudioError.self) { try mock.start() }
    mock.service(s,357)
    #expect(mock.owner.active == nil && s.report.resetCheck == .unconfirmed)
    print("Simulated R2 · three edges 2 ms apart · dispatch 7 / 57 / 107 ms · immediate stop at 107 ms")
}

@MainActor @Test func delayedModeReadbackKeepsCommandTimeSeparateFromObservation() throws {
    let mock = SignalFixture()
    let s = try mock.start()
    mock.push(0.35,15)
    mock.service(s,1)
    mock.service(s,12)
    #expect(s.report.requests.first?.observedAfterMS == nil)
    mock.feedbackObserved = true
    mock.ready = false
    mock.service(s,32)
    mock.service(s,39)
    #expect(s.report.observedRequests == 1 && s.report.requests.first?.observedAfterMS == 31)
    mock.clock = 41
    mock.owner.stop(s)
    #expect(mock.output.map(\.0) == [1,41] && mock.ends == 1)
    mock.owner.stop(s)
    #expect(mock.ends == 1 && mock.output.count == 2)
    mock.service(s,90)
    mock.feedbackObserved = false
    mock.ready = true
    mock.service(s,96)
    mock.service(s,291)
    #expect(mock.owner.active == nil && s.report.verifiedOffTransition)
    #expect(s.report.resetCheck == .offTransition && s.report.lastReadbackMS == 291)
    #expect(s.report.requests.compactMap(\.observedAfterMS) == [31,55])
    #expect(s.report.modeChanges.map(\.ms) == [0,32,96])
    #expect(s.report.elapsedMS == 41 && s.report.inputSource == .buffered)
    let fields = try #require(JSONSerialization.jsonObject(with:s.encodedReport()) as? [String:Any])
    #expect(fields["calibratedForce"] as? Bool == false)
    #expect(fields["resetCheck"] as? String == "offTransition")
    #expect((fields["requests"] as? [[String:Any]])?.last?["observedAfterMS"] as? Int == 55)
    #expect((fields["inputs"] as? [[String:Any]])?.first?["inputElapsedMS"] as? Int == 0)
    print("Simulated feedback / off readback · 31 / 55 ms · readback lasted 250 ms · no extra command")
}

@MainActor @Test func supersededFeedbackIsNotCreditedToOffAndCannotReactivate() throws {
    let mock = SignalFixture()
    let s = try mock.start()
    mock.push(0.38,1)
    mock.service(s,1)
    mock.clock = 3
    mock.owner.stop(s)
    mock.feedbackObserved = true
    mock.ready = false
    mock.service(s,43)
    mock.service(s,253)
    #expect(s.report.observedFeedback && s.report.observedRequests == 0)
    #expect(s.report.resetCheck == .unconfirmed && mock.output.count == 2)
    #expect(mock.owner.active == nil && mock.ends == 1)
}

@MainActor @Test func queueOwnershipRefusesConflictsAndRejectsStaleOwnerCallbacks() async throws {
    let mock = SignalFixture()
    mock.reserved = true
    #expect(throws:StudioError.self) { try mock.start() }
    #expect(mock.ends == 0 && mock.output.isEmpty && mock.owner.active == nil)
    mock.reserved = false
    mock.squeezeWhileArming = true
    #expect(throws:StudioError.self) { try mock.start() }
    #expect(mock.ends == 1 && !mock.ownsInput && mock.owner.active == nil)
    mock.squeezeWhileArming = false
    mock.position = 0
    let first = try mock.start()
    let stale = try #require(mock.notify)
    #expect(throws:StudioError.self) { try mock.start() }
    mock.push(0.6,3)
    mock.service(first,3)
    mock.connected = false
    mock.service(first,4)
    #expect(first.report.ended == .disconnected && first.report.resetCheck == .disconnected)
    #expect(!mock.ownsInput && mock.output.map(\.1) == [true,false])
    mock.connected = true
    mock.position = 0
    let next = try mock.start()
    mock.push(0.25,4)
    stale()
    await Task.yield()
    mock.owner.stop(first)
    #expect(mock.owner.active === next && mock.queue.count == 1 && mock.output.count == 2)
    mock.service(next,5)
    mock.allowed = false
    mock.service(next,8)
    #expect(next.report.ended == .inactive && !mock.ownsInput)
    #expect(mock.owner.active == nil && mock.ends == 3 && mock.output.count == 4)
}

@MainActor @Test func bufferedTrialFailsClosedOnStallsLossAndInvalidInput() throws {
    for reason in [TriggerTrial.End.queueFull,.staleInput,.ownershipLost,.interrupted,.invalidInput] {
        let mock = SignalFixture()
        let s = try mock.start()
        mock.push(0.3,1)
        mock.service(s,1)
        switch reason {
        case .queueFull: for i in 0..<TriggerTrialOwner.capacity { mock.push(0.6,Double(i+2)) }
        case .staleInput: mock.push(0.8,2,age:0.251)
        case .ownershipLost: mock.ownsInput = false
        case .invalidInput: mock.push(0.4,0.5)
        default: break
        }
        mock.service(s,reason == .interrupted ? 252 : 12)
        #expect(s.report.ended == reason && mock.output.map(\.1) == [true,false])
        #expect(mock.owner.active == nil && !mock.ownsInput && mock.ends == 1)
    }
}

@MainActor @Test func recoverySamplerAndReadbackDisconnectAreVisible() throws {
    let mock = SignalFixture()
    let s = try mock.start()
    mock.position = 0.42
    mock.service(s,8)
    #expect(s.report.inputs.first?.source == .recovery && s.report.inputs.first?.inputElapsedMS == nil)
    mock.owner.stop(s)
    mock.connected = false
    mock.service(s,10)
    #expect(mock.owner.active == nil && s.report.resetCheck == .disconnected)
    #expect(mock.output.count == 2 && mock.ends == 1)
}
