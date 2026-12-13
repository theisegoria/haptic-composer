import Foundation

extension StudioBench {
    static func measure(_ gate: String) throws -> ([BenchMetric],Int) {
        guard ["cpu"].contains(gate) else {
            throw StudioError("Available benchmark gates for this build: cpu.")
        }
        func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds-start)/1e6 }
        var rows = [BenchMetric]()

        var p = Project()
        p.bench.states = StateMix()
        let start = DispatchTime.now().uptimeNanoseconds
        let bake = try Bake(p)
        rows.append(BenchMetric("haptic.stateMix.render",elapsed(start),"ms"))
        rows.append(BenchMetric("haptic.stateMix.peak",Double(bake.scope.map { abs($0) }.max() ?? 0),"amplitude",threshold:1))
        rows.append(BenchMetric("haptic.stateMix.stolen",Double(bake.stolen),"voices",threshold:0))
        rows.append(.bytes("haptic.stateMix.drive",Data(bake.samples.map { UInt8(bitPattern:$0) })))
        let zones = try PressAction(material:"wood").compile(p.bench.materials)
        let residual = zones.map { abs($0.residual) }.reduce(0,+)/Double(zones.count)
        rows.append(BenchMetric("haptic.press.meanAbsoluteResidual",residual,"levels"))
        return (rows,789)
    }
}
