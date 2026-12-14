import Foundation

/// The original v1 files have event summaries only. Newer v1 files add the
/// complete timing block. Never interpret a partially written block as legacy.
struct TriggerArchive: Decodable {
    struct Header: Decodable {
        let format, channel, product: String
        let calibratedForce: Bool
        let action: PressAction
        let modulusGPa, poisson, gain: Double
        let normalizedStrengths: [Float]
        let started: Date
        let elapsedMS: UInt64
        let samples, feedbackRequests, offRequests, fractures: Int
        let peakTravel: Double
        let observedFeedback: Bool
        let ended: TriggerTrial.End
        let events: [TriggerTrial.Event]
    }

    struct Trace: Decodable {
        let inputSource: TriggerTrial.Source
        let inputs: [TriggerTrial.Input]
        let pressedEdges, releasedEdges, omittedInputs, queueHighWater: Int
        let maxServiceGapMS, lastReadbackMS: UInt64
        let requests: [TriggerTrial.Request]
        let modeChanges: [TriggerTrial.Readback]
        let resetCheck: TriggerTrial.ResetCheck
        enum CodingKeys: String, CodingKey {
            case inputSource, inputs, pressedEdges, releasedEdges, omittedInputs, queueHighWater
            case maxServiceGapMS, lastReadbackMS, requests, modeChanges, resetCheck
        }
    }

    let header: Header
    let trace: Trace?
    private let invalid = StudioError("The trigger test contains inconsistent settings, events or input timing.")

    init(from decoder: Decoder) throws {
        header = try Header(from:decoder)
        let keys = try decoder.container(keyedBy:Trace.CodingKeys.self)
        trace = keys.allKeys.isEmpty ? nil : try Trace(from:decoder)
    }

    var material: SurfacePreset {
        SurfacePreset(id:header.action.material,name:header.action.material,
                      modulusGPa:header.modulusGPa,poisson:header.poisson)
    }

    var block: TriggerReview.Block? {
        guard let trace else { return .legacy }
        if trace.omittedInputs > 0 { return .omittedChanges }
        if trace.queueHighWater == TriggerTrialOwner.capacity || header.ended == .queueFull { return .queueFull }
        if trace.maxServiceGapMS > TriggerTrial.maximumGapMS || header.ended == .interrupted { return .serviceGap }
        if trace.resetCheck == .waiting { return .resetPending }
        if header.ended != .stopped && header.ended != .timeout { return .interrupted }
        let allowed = TriggerTrial.durationMS + (header.ended == .timeout ? TriggerTrial.maximumGapMS : 0)
        if header.elapsedMS > allowed { return .timeLimit }
        if header.samples == 0 { return .noSamples }
        // Input entries describe changes only. A long steady hold is valid when
        // the watchdog kept polling. Bound the time that the sample count and
        // maximum gap could cover, allowing one final interval before Stop.
        if header.elapsedMS > TriggerTrial.maximumGapMS {
            let covered = header.elapsedMS-TriggerTrial.maximumGapMS
            let gap = trace.maxServiceGapMS
            if gap == 0 || UInt64(header.samples) < (covered+gap-1)/gap { return .serviceGap }
        }
        return nil
    }

    func validated() throws -> TriggerReview.Recording {
        let r = header
        guard r.format == "haptic.trigger-trial.v1", r.channel == "right", !r.calibratedForce,
              !r.product.isEmpty, !r.action.material.isEmpty,
              r.action.material.rangeOfCharacter(from:.controlCharacters) == nil,
              (0.1...1).contains(r.gain), r.samples >= 0, (0...1).contains(r.peakTravel),
              r.normalizedStrengths.count == 10,
              r.ended != .timeout || r.elapsedMS >= TriggerTrial.durationMS else { throw invalid }
        let zones = try r.action.compile([material])
        for (zone,strength) in zip(zones,r.normalizedStrengths) {
            guard abs(Float(Double(zone.strength)*r.gain/8)-strength) <= Float.ulpOfOne else { throw invalid }
        }
        if let trace { try validate(trace) }
        var events = [TriggerReview.Step](), feedback = 0, off = 0, yields = 0, observed = 0
        var previous: UInt64 = 0
        var requestIndex = 0
        for event in r.events {
            guard let kind = TriggerReview.Kind(rawValue:event.kind),
                  event.ms >= previous, (0...r.peakTravel).contains(event.travel) else { throw invalid }
            previous = event.ms
            if kind == .feedbackObserved {
                guard observed == 0, event.ms <= (trace?.lastReadbackMS ?? r.elapsedMS) else { throw invalid }
                if let trace {
                    guard trace.modeChanges.contains(where:{ $0.ms == event.ms && $0.mode == .feedback })
                    else { throw invalid }
                }
                observed += 1
            } else {
                guard event.ms <= r.elapsedMS else { throw invalid }
            }
            if kind == .yield { yields += 1 }
            var response: TriggerReview.Response?, delay: UInt64?
            if let mode = kind.mode {
                if mode == .off { off += 1 } else { feedback += 1 }
                if let trace {
                    let list = trace.requests
                    guard list.indices.contains(requestIndex), list[requestIndex].ms == event.ms,
                          list[requestIndex].mode == mode else { throw invalid }
                    if kind == .resetRequested {
                        guard requestIndex == list.count-1, event.ms == r.elapsedMS else { throw invalid }
                    } else if requestIndex > 0 {
                        guard event.ms-list[requestIndex-1].ms >= UInt64(TriggerTrial.intervalMS) else { throw invalid }
                    }
                    delay = list[requestIndex].observedAfterMS
                    requestIndex += 1
                    response = delay != nil ? .observed : (requestIndex < list.count ? .superseded : .unobserved)
                }
            }
            events.append(.init(ms:event.ms,kind:kind,travel:event.travel,response:response,observedAfterMS:delay))
        }
        guard feedback == r.feedbackRequests, off == r.offRequests, yields == r.fractures,
              observed == (r.observedFeedback ? 1 : 0), requestIndex == (trace?.requests.count ?? 0) else { throw invalid }
        let timing = trace.map { self.timing($0,events:events) }
        return .init(ended:r.ended,elapsedMS:r.elapsedMS,samples:r.samples,peakTravel:r.peakTravel,
                     gain:r.gain,material:material.id,feedbackRequests:feedback,offRequests:off,
                     fractures:yields,timing:timing,events:events)
    }

    private func timing(_ trace: Trace, events: [TriggerReview.Step]) -> TriggerReview.Timing {
        let delays = trace.requests.compactMap(\.observedAfterMS).sorted()
        let midpoint = delays.count/2
        let median = delays.isEmpty ? nil : (Double(delays[midpoint])+Double(delays[(delays.count-1)/2]))/2
        return .init(source:trace.inputSource,changes:trace.inputs.count,omitted:trace.omittedInputs,
                     pressed:trace.pressedEdges,released:trace.releasedEdges,queueHighWater:trace.queueHighWater,
                     maxServiceGapMS:trace.maxServiceGapMS,lastReadbackMS:trace.lastReadbackMS,resetCheck:trace.resetCheck,
                     observed:delays.count,superseded:events.count { $0.response == .superseded },
                     unobserved:events.count { $0.response == .unobserved },
                     medianReadbackMS:median,maximumReadbackMS:delays.last,
                     maximumReportedInputAgeMS:trace.inputs.compactMap(\.reportedAgeMS).max())
    }

    private func validate(_ t: Trace) throws {
        guard t.inputSource != .recovery, t.inputs.count <= TriggerTrial.maximumRecordedChanges,
              header.samples >= t.inputs.count, (0...(header.samples-t.inputs.count)).contains(t.omittedInputs),
              (0...header.samples).contains(t.pressedEdges), (0...header.samples).contains(t.releasedEdges),
              (0...TriggerTrialOwner.capacity).contains(t.queueHighWater),
              t.maxServiceGapMS <= header.elapsedMS, t.modeChanges.first?.ms == 0,
              t.modeChanges.first?.mode == .off, (t.modeChanges.last?.ms ?? 0) <= t.lastReadbackMS,
              t.requests.count <= Int(TriggerTrial.durationMS)/Int(TriggerTrial.intervalMS)+2 else { throw invalid }
        var position = 0.0, peak = 0.0
        var lastMS: UInt64 = 0, deviceMS: Double?
        var pressed = 0, released = 0
        for input in t.inputs {
            guard input.ms >= lastMS, input.ms <= header.elapsedMS, input.ms < TriggerTrial.durationMS,
                  (0...1).contains(input.travel), input.travel == 0 || input.travel > 0.02,
                  input.travel != position, (t.inputSource == .direct) == (input.source == .direct) else { throw invalid }
            if input.source == .buffered {
                guard let stamp = input.inputElapsedMS, let age = input.reportedAgeMS,
                      deviceMS.map({ stamp >= $0 }) ?? (stamp == 0),
                      (0...Double(TriggerTrial.maximumGapMS)).contains(age) else { throw invalid }
                deviceMS = stamp
            } else if input.inputElapsedMS != nil || input.reportedAgeMS != nil { throw invalid }
            if position == 0 { pressed += 1 }
            if input.travel == 0 { released += 1 }
            position = input.travel
            peak = max(peak,position)
            lastMS = input.ms
        }
        guard pressed <= t.pressedEdges, released <= t.releasedEdges, peak <= header.peakTravel,
              t.omittedInputs > 0 || (pressed == t.pressedEdges && released == t.releasedEdges && peak == header.peakTravel)
        else { throw invalid }
        try checkModeChanges(t)
    }

    private func checkModeChanges(_ t: Trace) throws {
        for (a,b) in zip(t.modeChanges,t.modeChanges.dropFirst()) {
            guard a.ms <= b.ms, a.mode != b.mode else { throw invalid }
        }
        for (a,b) in zip(t.requests,t.requests.dropFirst()) {
            guard a.ms <= b.ms else { throw invalid }
        }
        // Only a fresh mode transition while a request was current may support
        // its reported delay. A timestamp tied with a request is ambiguous, so
        // preserve its original attribution and never fill in a missing delay.
        var index = 1
        for (i,request) in t.requests.enumerated() {
            guard request.ms <= header.elapsedMS, request.mode != .other else { throw invalid }
            let end = i+1 < t.requests.count ? t.requests[i+1].ms : t.lastReadbackMS
            if let delay = request.observedAfterMS {
                guard end >= request.ms, delay <= end-request.ms else { throw invalid }
            }
            let observed = request.observedAfterMS.map { request.ms+$0 }
            var found = false
            while index < t.modeChanges.count {
                let change = t.modeChanges[index]
                if change.ms > end { break }
                if change.ms >= request.ms, change.mode == request.mode {
                    if observed == change.ms { found = true; index += 1; break }
                    if change.ms > request.ms && change.ms < end { throw invalid }
                }
                if change.ms == end, observed != end { break }
                index += 1
            }
            guard found == (observed != nil) else { throw invalid }
        }
        if t.resetCheck == .offTransition {
            guard t.requests.last?.mode == .off, t.requests.last?.observedAfterMS != nil,
                  t.modeChanges.last?.mode == .off else { throw invalid }
        }
        guard (header.feedbackRequests == 0) == (t.resetCheck == .notNeeded) else { throw invalid }
    }
}
