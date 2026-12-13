import Foundation
import Testing
@testable import StudioKit

@MainActor private final class TestTrigger: TriggerPort {
    let product = "Fake right trigger"
    var connected = true
    var ready = true
    var position = 0.0
    var feedbackObserved = false
    var calls: [[Float]?] = []
    func feedback(_ strengths: [Float]) { calls.append(strengths) }
    func off() { calls.append(nil) }
}

@MainActor private func trial(_ port: TestTrigger, gain: Double = 0.25) throws -> TriggerTrial {
    try TriggerTrial(action:PressAction(material:"wood"),materials:SurfacePreset.stock,gain:gain,port:port)
}

@MainActor @Test func triggerTrialNeedsReleasedInputAndNeverArmsOnOpen() throws {
    let device = TestTrigger()
    for gain in [Double.nan,-1,0,1.01] {
        #expect(throws:StudioError.self) { try trial(device,gain:gain) }
    }
    device.ready = false
    #expect(throws:StudioError.self) { try trial(device) }
    device.ready = true
    device.connected = false
    #expect(throws:StudioError.self) { try trial(device) }
    device.connected = true
    device.position = 0.2
    #expect(throws:StudioError.self) { try trial(device) }
    device.position = 0.018
    let session = try trial(device)
    for tick in 0...300 { session.tick(milliseconds:UInt64(tick)) }
    #expect(throws:StudioError.self) { try session.encodedReport() }
    session.finish()
    #expect(device.calls.isEmpty)
    #expect(!session.report.observedFeedback)
}

@MainActor @Test func triggerTrialUsesEveryZoneAndKeepsBriefReleases() throws {
    let device = TestTrigger()
    let session = try trial(device,gain:0.75)
    let zones = try PressAction(material:"wood").compile(SurfacePreset.stock)
    for tick in 0...200 {
        device.position = tick == 0 || tick == 8 || tick >= 199 ? 0 : 0.38
        session.tick(milliseconds:UInt64(tick))
    }
    #expect(session.report.events.map(\.ms) == [1,51,101,199])
    let expected = zones.map { Float($0.strength)*0.75/8 }
    #expect(device.calls == [expected,nil,expected,nil])
    #expect(!session.report.observedFeedback)
    session.finish()
    #expect(device.calls.count == 4)
    #expect(session.report.offRequests == 2)
}

@MainActor @Test func triggerTrialUsesNonlinearYieldAndObservesFeedbackSeparately() throws {
    var press = PressAction(material:"wood")
    press.depthTableM = (0...9).map { Double($0*$0)*0.000001 }
    press.yieldForceN = try press.compile(SurfacePreset.stock)[9].forceN / 4
    let device = TestTrigger()
    let session = try TriggerTrial(action:press,materials:SurfacePreset.stock,gain:1,port:device)
    device.position = 0.5
    session.tick(milliseconds:1)
    #expect(session.report.feedbackRequests == 1 && !session.report.observedFeedback)
    #expect(session.report.fractures == 0)
    device.feedbackObserved = true
    device.position = 0.95
    for tick in 20...320 { session.tick(milliseconds:UInt64(tick)) }
    #expect(session.report.fractures == 1 && session.report.offRequests == 1)
    #expect(session.report.events.map(\.kind) == ["feedbackRequested","feedbackObserved","yield","offRequested"])
    #expect(session.report.observedFeedback)
    session.finish()
    let fields = try #require(JSONSerialization.jsonObject(with:try session.encodedReport()) as? [String:Any])
    #expect(fields["calibratedForce"] as? Bool == false)
    #expect(fields["product"] as? String == device.product)
    #expect(fields["ended"] as? String == "stopped")
    #expect(fields["fractures"] as? Int == 1)
}

@MainActor @Test func triggerTrialHoldResetsImmediatelyOnStopAndNeverRestarts() throws {
    var press = PressAction(material:"wood")
    press.onYield = .hold
    press.yieldForceN = 1
    for reason in [TriggerTrial.End.stopped,.settingsChanged,.inactive] {
        let device = TestTrigger()
        let session = try TriggerTrial(action:press,materials:SurfacePreset.stock,gain:1,port:device)
        device.position = 1
        session.tick(milliseconds:8)
        #expect(session.report.fractures == 0)
        session.finish(reason)
        session.tick(milliseconds:60)
        session.finish()
        #expect(device.calls.count == 2 && device.calls[1] == nil)
        #expect(session.report.events.last?.kind == "resetRequested")
        #expect(session.report.ended == reason)
    }
}

@MainActor @Test func triggerTrialAbortsOnInvalidOrMissingInput() throws {
    for failure in 0..<4 {
        let port = TestTrigger()
        let session = try trial(port)
        port.position = 0.25
        session.tick(milliseconds:10)
        switch failure {
        case 0: port.position = .nan
        case 1: port.connected = false
        case 2: port.position = 1.01
        default: break
        }
        session.tick(milliseconds:failure == 3 ? 5 : 12)
        #expect(session.report.ended == (failure == 1 ? .disconnected : .invalidInput))
        port.connected = true
        port.position = 1
        session.tick(milliseconds:100)
        #expect(port.calls.count == 2 && port.calls[1] == nil)
    }
}

@MainActor @Test func triggerTrialStopsAfterSamplingGapOrTimeLimit() throws {
    let a = TestTrigger()
    let interrupted = try trial(a)
    a.position = 0.3
    interrupted.tick(milliseconds:1)
    interrupted.tick(milliseconds:252)
    #expect(interrupted.report.ended == .interrupted && a.calls.count == 2)
    let b = TestTrigger()
    let bounded = try trial(b)
    b.position = 0.5
    for t in stride(from:UInt64(0),through:TriggerTrial.durationMS,by:8) {
        bounded.tick(milliseconds:t)
    }
    #expect(bounded.report.ended == .timeout)
    #expect(bounded.report.elapsedMS == 12000)
    #expect(b.calls.count == 2 && b.calls[1] == nil)
}

@MainActor @Test func triggerTrialFirstSampleBreakThenRepressAlwaysResets() throws {
    var press = PressAction(material:"wood")
    press.yieldForceN = try press.compile(SurfacePreset.stock)[9].forceN / 2
    for reason in [TriggerTrial.End.stopped,.disconnected,.timeout] {
        let device = TestTrigger()
        let session = try TriggerTrial(action:press,materials:SurfacePreset.stock,gain:0.5,port:device)
        // Cross yield on the very first poll, before requesting a profile.
        device.position = 1
        session.tick(milliseconds:8)
        session.tick(milliseconds:16)
        device.position = 0
        session.tick(milliseconds:24)
        #expect(device.calls.isEmpty)
        #expect(session.report.fractures == 1)
        device.position = 0.2
        session.tick(milliseconds:72)
        #expect(session.report.feedbackRequests == 1)
        if reason == .disconnected { device.connected = false; session.tick(milliseconds:80) }
        else if reason == .timeout { session.tick(milliseconds:TriggerTrial.durationMS) }
        else { session.finish() }
        #expect(session.report.ended == reason)
        #expect(device.calls == [session.report.normalizedStrengths,nil])
        #expect(session.report.events.map(\.kind) == ["yield","feedbackRequested","resetRequested"])
    }
}
