import Foundation

extension Engine {
    public static func preview(_ project: Project, mode: Int, time: Double) throws -> Preview {
        try Session(project).preview(mode: mode, time: time)
    }

    public struct Session: Sendable {
        public let project: Project
        private let bake: Bake
        private let curves: [[Float]]

        public init(_ project: Project) throws {
            self.project = project
            let bake = try Bake(project)
            self.bake = bake
            let columns = min(320, bake.frames)
            var curves = [[Float]]()
            for side in 0...1 {
                var envelope = [Float]()
                for i in 0..<columns {
                    let range = i * bake.frames / columns ..< (i+1) * bake.frames / columns
                    var peak: Float = 0
                    for k in range {
                        peak = max(peak, abs(Float(bake.samples[k*2+side])) / 127)
                    }
                    envelope.append(peak)
                }
                curves.append(envelope)
            }
            self.curves = curves
        }

        public var duration: Double { Double(bake.frames)/3000 }
        public func plot(at time: Double) -> BenchPlot { plot(at: time, channel: nil) }

        /// A nil channel follows the stronger side of the visible mixed waveform.
        public func plot(at time: Double, channel: BenchPlot.Channel?) -> BenchPlot {
            BenchPlot(bake: bake, progress: time, channel: channel)
        }

        /// The inspector may have changed while the previous preview was still visible.
        func matchingBake(for source: Project) -> Bake? { source == project ? bake : nil }

        public func preview(mode: Int, time: Double) -> Preview {
            let columns = curves[0].count
            var mesh = Mesh()
            let violet = SIMD3<Float>(0.65, 0.45, 1)
            let mint = SIMD3<Float>(0.22, 0.91, 0.77)
            let line = SIMD3<Float>(0.32, 0.38, 0.49)
            let pointer = SIMD3<Float>(1, 0.82, 0.4)
            let cursor = Float(max(0, min(1, time)))
            let frame = min(bake.frames - 1, Int(cursor * Float(bake.frames)))
            var metrics = [
                ("Duration", String(format: "%.3f s", Double(bake.frames) / 3000)),
                ("Peak voices", "\(bake.peakVoices) / 16"),
                ("Stolen", "\(bake.stolen)"),
                ("Peak drive", String(format: "%.1f%%", (curves.joined().max() ?? 0) * 100))
            ]
            switch mode {
            case 2:
                let strengths = resistance(project)
                let position = min(9, Int(cursor * 10))
                metrics = [("Zone", "\(position)"), ("Strength", "\(strengths[position]) / 8"), ("Stops", "2")]
                for (i, strength) in strengths.enumerated() {
                    let x = Float(i) * 0.26 - 1.17
                    let height = Float(strength) * 0.19
                    let color = i == position ? pointer : (i == 3 || i == 7 ? violet : mint)
                    mesh.box([x, -0.75 + height/2, 0], size: [0.204, height, 0.23], color: color)
                    mesh.line([x, -0.84, 0], [x, -0.93, 0], line)
                }
                mesh.line([-1.32, -0.75, 0], [1.32, -0.75, 0], line)
                mesh.sphere([cursor*2.6-1.3, 0.88, 0], radius: 0.052, color: pointer)
            case 1:
                let n = min(384, bake.frames)
                let start = min(bake.frames - n, max(0, frame - n/2))
                var peak: (Int, Double) = (0, 0)
                for bin in 1...64 {
                    let f = Double(bin) * 3000 / 384
                    for side in 0...1 {
                        var re = 0.0, im = 0.0
                        for k in 0..<n {
                            let window = 0.5 - 0.5 * cos(2 * .pi * Double(k) / Double(n-1))
                            let x = Double(bake.samples[2*(start+k)+side]) / 127 * window
                            let phase = 2 * .pi * f * Double(k) / 3000
                            re += cos(phase) * x
                            im -= sin(phase) * x
                        }
                        let magnitude = hypot(re, im) * 4 / Double(n)
                        if magnitude > peak.1 { peak = (Int(f.rounded()), magnitude) }
                        let height = max(0.008, min(0.8, Float(sqrt(magnitude)) * 1.05))
                        let sign: Float = side == 0 ? 1 : -1
                        let x = Float(bin-1) * 2.56 / 63 - 1.28
                        mesh.box([x, sign * (0.08 + height/2), 0], size: [0.03, height, 0.11],
                                 color: side == 0 ? violet : mint)
                    }
                }
                metrics.append(("Peak", peak.1 > 0 ? "\(peak.0) Hz" : "Silent"))
                mesh.line([-1.33, 0, 0], [1.33, 0, 0], line)
            default:
                // Two mirrored traces, each column covering all samples in its time interval.
                for i in 0...10 {
                    let x = 2.6 * Float(i) / 10 - 1.3
                    mesh.line([x,-0.82,-0.02], [x,0.82,-0.02], line * 0.5, width: 0.004)
                }
                for side in 0...1 {
                    let offset: Float = side == 0 ? 0.44 : -0.44
                    mesh.line([-1.33,offset,0], [1.33,offset,0], line, width: 0.009)
                    for i in 0..<columns {
                        let x = 2.6 * Float(i) / Float(columns-1) - 1.3
                        let h = curves[side][i] * 0.78
                        if h > 0.001 {
                            mesh.box([x,offset,0], size: [1.95/Float(columns),h,0.07], color: side == 0 ? violet : mint)
                        }
                    }
                }
                let x = cursor * 2.6 - 1.3
                mesh.line([x,-0.87,0.055], [x,0.87,0.055], pointer)
                mesh.sphere([x,0.87,0.055], radius: 0.036, color: pointer)
            }
            return Preview(mesh: mesh, metrics: metrics, curves: curves, labels: ["Left peak", "Right peak"], duration: Double(bake.frames) / 3000)
        }
    }
}
