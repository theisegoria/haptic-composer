import SwiftUI
import StudioKit

struct BenchView: View {
    @Binding var project: Project
    let session: Engine.Session
    @Binding var time: Double
    @Environment(\.colorScheme) private var scheme

    private func edit<T>(_ path: WritableKeyPath<Workbench,T>) -> Binding<T> {
        Binding(get: { project.bench[keyPath: path] }, set: { value in
            var p = project
            p.bench[keyPath: path] = value
            p.bench.singleEvent = true
            project = p
        })
    }

    private func parameter(_ key: String) -> Binding<Double> {
        Binding(get: { project[key] }, set: { value in
            var p = project
            p[key] = value
            p.bench.singleEvent = true
            project = p
        })
    }

    var body: some View {
        let plot = session.plot(at: time)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Contact type", selection: edit(\.kind)) {
                        Text("Impact").tag("impact")
                        Text("Slide").tag("slide")
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 180)
                    Spacer()
                    Toggle("Single contact", isOn: $project.bench.singleEvent).toggleStyle(.switch).controlSize(.small)
                        .help("Switch between the card settings and the complete input sequence.")
                }
                HStack(spacing: 7) {
                    materialCard("Material A", edit(\.a))
                    materialCard("Material B", edit(\.b))
                    if project.bench.kind == "impact" {
                        numberCard("Mass", parameter("mass"), 0.05...5, "kg")
                        numberCard("Drop height", parameter("height"), 0...3, "m")
                    } else {
                        numberCard("Slide speed", edit(\.speed), 0...20, "m/s")
                        numberCard("Force", edit(\.force), 0...1000, "N")
                    }
                }
                readouts(plot)
                ScopeGraph(plot: plot, spectrum: false, playhead: time * session.duration)
                ScopeGraph(plot: plot, spectrum: true, playhead: time * session.duration)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Signal path").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        chip("Director", true)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                        chip("Limiter + dither", true)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                        chip("3 kHz", true)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                        #if HC_ENABLE_CTACTILE
                        chip("Tactile", true)
                        #else
                        chip("Tactile", false)
                        #endif
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                        chip("DualSense", false)
                    }.font(.caption).imageScale(.small).foregroundStyle(.tertiary)
                }.padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    note("exclamationmark.triangle", "Every number here is a starting value. Nothing has been felt on hardware yet.", strong: true)
                    #if !HC_ENABLE_CTACTILE
                    note("gamecontroller", "Tactile is not linked, so this bench can’t play to a controller. Build with script/build_with_tactile.sh and the macOS CTactile framework.")
                    #endif
                    note("speaker.slash", "Marathon Spatial is not linked, so the bench makes no sound. Export the timed events for use in an audio host.")
                    note("function", "Impulse and Hertz contact time use the same formulas as Marathon Spatial, calculated here.")
                }
                .padding(.top, 4)
            }.padding(Theme.Spacing.inspector)
        }
    }

    /// The four numbers that describe the current contact, as one row of tiles.
    @ViewBuilder private func readouts(_ plot: BenchPlot) -> some View {
        HStack(spacing: 7) {
            if project.bench.kind == "impact" {
                let contact = project.bench.impact(mass: project["mass"], height: project["height"])
                readout("Impulse", String(format: "%.3f", contact.impulse), "N·s")
                readout("Contact time", String(format: "%.3f", contact.milliseconds), "ms")
            } else {
                readout("Slide speed", String(format: "%.2f", project.bench.speed), "m/s")
                readout("Force", String(format: "%.1f", project.bench.force), "N")
            }
            readout("Carrier", String(format: "%.0f", plot.carrier), "Hz")
            readout("Decay", String(format: "%.1f", plot.decayMS), "ms")
        }
    }

    private func readout(_ title: LocalizedStringKey, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                Text(verbatim: unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.accent.opacity(scheme == .dark ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .accessibilityElement(children: .combine)
    }

    private func note(_ icon: String, _ text: LocalizedStringKey, strong: Bool = false) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: icon).foregroundStyle(strong ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
        }
        .font(.caption).foregroundStyle(strong ? .primary : .secondary)
    }

    private func chip(_ text: LocalizedStringKey, _ available: Bool) -> some View {
        Text(text).foregroundStyle(available ? Color.primary : Color.secondary)
            .padding(.horizontal,8).padding(.vertical,4)
            .background(available ? Theme.accent.opacity(0.15) : .clear, in: Capsule())
            .overlay(Capsule().stroke(available ? .clear : Theme.separator))
    }

    private func materialCard(_ title: LocalizedStringKey, _ selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Picker(title,selection: selection) {
                ForEach(project.bench.materials) { Text(verbatim:$0.displayName).tag($0.id) }
            }.labelsHidden().controlSize(.small)
        }.frame(maxWidth: .infinity,alignment: .leading).padding(9)
            .background(.quaternary.opacity(0.45),in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private func numberCard(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                TextField(title,value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound,max(range.lowerBound,$0)) }),
                          format: .number.precision(.fractionLength(0...2))).monospacedDigit()
                    .accessibilityValue("\(value.wrappedValue) \(unit)")
                Text(unit).foregroundStyle(.secondary)
            }.controlSize(.small)
        }.frame(maxWidth: .infinity,alignment: .leading).padding(9)
            .background(.quaternary.opacity(0.45),in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }
}

struct ScopeGraph: View {
    let plot: BenchPlot
    let spectrum: Bool
    let playhead: Double
    @Environment(\.colorSchemeContrast) private var contrast
    private var summary: String {
        if spectrum {
            let bin = plot.spectrum.indices.max { plot.spectrum[$0] < plot.spectrum[$1] } ?? 0
            return String(format:NSLocalizedString("Spectrum, strongest bin %.0f Hz. Shaded device band 50 to 400 Hz.",comment:"Bench measurement"),Double(bin)*3000/384)
        }
        return String(format:NSLocalizedString("Waveform, %.1f milliseconds. Peak %.1f percent at %.1f milliseconds.",comment:"Bench measurement"),plot.seconds*1000,plot.peak*100,plot.peakMS)
    }
    var body: some View {
        VStack(alignment: .leading,spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(spectrum ? "Spectrum" : "Haptic waveform")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.hudText)
                Spacer()
                if spectrum { Text("Device band · 50–400 Hz").font(.caption).foregroundStyle(Theme.hudSecondary.opacity(0.7)) }
                else { Text("3 kHz · 8-bit steps").font(.caption).foregroundStyle(Theme.hudSecondary.opacity(0.7)) }
            }
            Canvas { context, size in
                let w = size.width, h = size.height
                let stroke: CGFloat = contrast == .increased ? 2.5 : 1.6
                let grid = Color.white.opacity(contrast == .increased ? 0.22 : 0.08)
                if spectrum {
                    context.fill(Path(roundedRect: CGRect(x: w/15, y: 0,width: w*350/750,height: h), cornerRadius: 3),
                                 with: .color(Theme.accentLight.opacity(0.13)))
                }
                for i in 0...8 {
                    let x = min(w-1, w * CGFloat(i)/8)
                    context.fill(Path(CGRect(x: x,y: 0,width: 1,height: h)), with: .color(grid))
                }
                if !spectrum { context.fill(Path(CGRect(x: 0,y: h/2,width: w,height: 1)), with: .color(grid)) }
                let values = spectrum ? plot.spectrum : plot.signal
                let peak = max(0.05,values.map { abs($0) }.max() ?? 0.05)
                func point(_ i: Int, _ value: Float) -> CGPoint {
                    let v = CGFloat(value/peak)
                    return CGPoint(x: CGFloat(i)*w/CGFloat(max(1,values.count-1)),y: spectrum ? h*(1-0.94*v) : h*(0.5-0.46*v))
                }
                var wave = Path()
                wave.move(to: point(0,values[0]))
                for i in 1..<values.count { wave.addLine(to: point(i,values[i])) }
                if spectrum {
                    var area = wave
                    area.addLine(to: CGPoint(x: w, y: h)); area.addLine(to: CGPoint(x: 0, y: h)); area.closeSubpath()
                    context.fill(area, with: .linearGradient(Gradient(colors: [Theme.accentLight.opacity(0.42), Theme.accentLight.opacity(0.02)]),
                                                             startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                }
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: 4))
                    glow.stroke(wave,with:.color(Theme.accentLight.opacity(0.55)),lineWidth:stroke+2)
                }
                context.stroke(wave,with:.color(Theme.accentLight),lineWidth:stroke+0.4)
                if !spectrum {
                    var steps = Path()
                    steps.move(to: point(0,plot.steps[0]))
                    for i in 1..<plot.steps.count {
                        steps.addLine(to: point(i,plot.steps[i-1]))
                        steps.addLine(to: point(i,plot.steps[i]))
                    }
                    context.stroke(steps,with:.color(.white.opacity(0.72)),lineWidth:stroke*0.58)
                    let x = (playhead-plot.start)/plot.seconds * w
                    context.fill(Path(CGRect(x:x,y:0,width:1.5,height:h)),with:.color(.white.opacity(0.85)))
                }
            }.frame(height: spectrum ? 72 : 112).clipped()
            HStack {
                ForEach(0...4,id:\.self) { i in
                    if i > 0 { Spacer() }
                    Text(String(format: spectrum ? "%.0f Hz" : "%.1f ms",
                                spectrum ? Double(i)*187.5 : 1000 * (plot.start + Double(i)*plot.seconds/4)))
                }
            }.font(.caption2).monospacedDigit().foregroundStyle(Theme.hudSecondary.opacity(0.62))
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 9)
        .background(Theme.viewportBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.viewportPanel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.viewportPanel).strokeBorder(.white.opacity(0.07)))
        .accessibilityElement(children: .ignore).accessibilityLabel(summary)
    }
}

struct DialEditor: View {
    @Binding var project: Project
    private func strength(_ i: Int) -> Binding<Double> {
        Binding(get: { project.wantedZones[i] }, set: { value in
            var updated = project.wantedZones
            updated[i] = min(8,max(1,value))
            project.bench.zones = updated
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ten-zone resistance").font(.title2.bold())
            Text("Drag a column or enter the desired strength. The violet steps show the compiled dial.").foregroundStyle(.secondary)
            GeometryReader { geometry in
                let h = geometry.size.height, w = geometry.size.width / 10
                Canvas { context,size in
                    var steps = Path()
                    for i in 0..<10 {
                        let x = CGFloat(i)*w
                        let v = project.wantedZones[i]
                        let y = h*(8-v)/8
                        let compiled = h*(8-v.rounded())/8
                        context.fill(Path(CGRect(x:x+3,y:y,width:w-6,height:h-y)),with:.color(Theme.accent.opacity(0.18)))
                        if i == 0 { steps.move(to:CGPoint(x:x,y:compiled)) }
                        steps.addLine(to:CGPoint(x:x,y:compiled))
                        steps.addLine(to:CGPoint(x:x+w,y:compiled))
                        context.fill(Path(ellipseIn:CGRect(x:x+w/2-5,y:y-5,width:10,height:10)),with:.color(.primary))
                    }
                    context.stroke(steps,with:.color(Theme.accent),lineWidth:3)
                }
                .contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard w > 0, h > 0 else { return }
                    let zone = min(9,max(0,Int(drag.location.x/w)))
                    strength(zone).wrappedValue = 8 * (1-drag.location.y/h)
                }).accessibilityHidden(true)
            }.frame(minHeight: 130)
            HStack(spacing: 4) {
                ForEach(0...9,id:\.self) { i in
                    let target = project.wantedZones[i]
                    VStack {
                        Text("\(i)").font(.caption)
                        TextField("Zone \(i)", value: strength(i), format: .number.precision(.fractionLength(0...1)))
                            .multilineTextAlignment(.center).accessibilityLabel("Zone \(i) strength")
                        Text(String(format: "%+.1f",target.rounded()-target)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Residual · compiled minus requested strength").font(.caption).foregroundStyle(.secondary)
        }.padding(20)
    }
}

struct LibrarySheet: View {
    let project: Project
    let finished: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rules: URL?
    @State private var events: URL?
    @State private var output: URL?
    @State private var error: String?
    @State private var working = false
    var body: some View {
        VStack(alignment: .leading,spacing: 16) {
            Text("Bake a Tactile library").font(.title2.bold())
            LabeledContent("Rules", value: rules?.lastPathComponent ?? String(localized:"Current document"))
            Button("Choose Rules…") {
                let panel = NSOpenPanel()
                if panel.runModal() == .OK { rules = panel.url }
            }
            LabeledContent("Events", value: events?.lastPathComponent ?? String(localized:"Current bench"))
            Button("Choose Events Folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                if panel.runModal() == .OK { events = panel.url }
            }
            LabeledContent("Library", value: output?.lastPathComponent ?? String(localized:"Choose a new folder"))
            Button("Choose Destination…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Contacts.tactilelibrary"
                if panel.runModal() == .OK { output = panel.url }
            }
            Text("haptic-composer bake --rules r.hapticrules --events dir/ --library out/")
                .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Bake") { bake() }.keyboardShortcut(.defaultAction).disabled(output == nil || working)
            }
        }.padding(24).frame(width: 450)
    }
    private func bake() {
        guard let output else { return }
        working = true
        let files = (rules,events,project)
        Task {
            defer { working = false }
            do {
                try await Task.detached {
                    let recipes = try files.0.map { try Project.read(Data(contentsOf: $0)) }
                    try Engine.library(current: files.2, rules: recipes, events: files.1, output: output)
                }.value
                finished(output); dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
