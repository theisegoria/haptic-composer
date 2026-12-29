import SwiftUI
import StudioKit

struct BenchView: View {
    @Binding var project: Project
    let session: Engine.Session
    @Binding var time: Double
    @Environment(\.colorScheme) private var scheme
    @SceneStorage("benchScopeChannel") private var scopeChannel = -1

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
        let plot = session.plot(at: time, channel: BenchPlot.Channel(rawValue: scopeChannel))
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Contact type", selection: edit(\.kind)) {
                        Text("Impact").tag("impact")
                        Text("Slide").tag("slide")
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 180)
                    if project.bench.kind == "slide" {
                        Toggle("Stick-slip", isOn: Binding(
                            get: { project.bench.stickSlip == true },
                            set: { edit(\.stickSlip).wrappedValue = $0 ? true : nil }
                        )).controlSize(.small)
                    }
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
                HStack {
                    if project.bench.kind == "impact" {
                        let contact = project.bench.impact(mass: project["mass"], height: project["height"])
                        Text(String(format:NSLocalizedString("Impact · %.3f N·s · %.3f ms",comment:"Bench measurement"),contact.impulse,contact.milliseconds)).monospacedDigit()
                    } else {
                        Text(String(format:NSLocalizedString("Slide · %.2f m/s · %.1f N",comment:"Bench measurement"),project.bench.speed,project.bench.force))
                    }
                    Spacer()
                    Text(String(format: "%.0f Hz · %.1f ms",plot.carrier,plot.decayMS)).monospacedDigit()
                }.font(.callout.weight(.medium))
                Text("Impulse and Hertz contact time are calculated here.")
                    .font(.caption).foregroundStyle(.secondary)
                ScopeChannels(plot: plot, choice: $scopeChannel)
                ScopeGraph(plot: plot, spectrum: false, playhead: time * session.duration)
                ScopeGraph(plot: plot, spectrum: true, playhead: time * session.duration)
                VStack(alignment: .leading, spacing: 4) {
                    #if !HC_ENABLE_CTACTILE
                    Text("This build can’t play to a controller.")
                    #endif
                    Text("The bench makes no sound. Export the timed events for use in an audio host.")
                    Text("Every number here is a starting value. Nothing has been felt on hardware yet.").fontWeight(.medium)
                }
                .font(.caption).fixedSize(horizontal: false,vertical: true).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.accent.opacity(scheme == .dark ? 0.18 : 0.09), in: RoundedRectangle(cornerRadius: 9))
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
                }.font(.caption)
            }.padding(Theme.Spacing.inspector)
        }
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
            .background(Theme.panel,in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private func numberCard(_ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                NumberField(title: title,value: value,range: range)
                    .accessibilityValue("\(value.wrappedValue) \(unit)")
                Text(unit).foregroundStyle(.secondary)
            }.controlSize(.small)
        }.frame(maxWidth: .infinity,alignment: .leading).padding(9)
            .background(Theme.panel,in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }
}

/// Takes a number as it is typed, but only one within the range: the 0 of 0.7 must not become the smallest mass.
/// Return, or leaving the field, moves any other number to the nearest end of the range.
struct NumberField: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { value.formatted(.number.precision(.fractionLength(0...2))) }
    /// Nothing while the text is what the value already shows, so that rounding never edits it.
    private var typed: Double? { text == shown ? nil : try? Double(text,format: .number) }

    var body: some View {
        TextField(title,text: $text).monospacedDigit().focused($focused)
            .onAppear { text = shown }
            .onChange(of: text) { if focused, let typed, range.contains(typed), typed != value { value = typed } }
            .onChange(of: value) { if !focused || typed.map({ range.contains($0) && $0 != value }) ?? false { text = shown } }
            .onChange(of: focused) { if !focused { finish() } }
            .onSubmit(finish)
    }

    private func finish() {
        if let typed, typed.isFinite {
            let next = min(range.upperBound,max(range.lowerBound,typed))
            if next != value { value = next }
        }
        text = shown
    }
}

struct ScopeChannels: View {
    let plot: BenchPlot
    @Binding var choice: Int

    var body: some View {
        HStack(spacing: 12) {
            Picker("Actuator", selection: $choice) {
                Text("Auto").tag(-1)
                Text("Left").tag(BenchPlot.Channel.left.rawValue)
                Text("Right").tag(BenchPlot.Channel.right.rawValue)
            }
            .pickerStyle(.segmented).fixedSize().controlSize(.small)
            .help("Auto follows the higher peak in the waveform. Choosing a side changes only the graphs.")
            Spacer(minLength: 0)
            peak("Left", plot.leftPeak, .left)
            peak("Right", plot.rightPeak, .right)
        }
    }

    private func peak(_ title: LocalizedStringKey, _ value: Float, _ side: BenchPlot.Channel) -> some View {
        let shown = plot.channel == side
        return HStack(spacing: 4) {
            Image(systemName: "waveform").opacity(shown ? 1 : 0).accessibilityHidden(true)
            Text(title)
            Text(value, format: .percent.precision(.fractionLength(1)))
        }
        .font(.callout.monospacedDigit())
        .fontWeight(shown ? .semibold : .regular)
        .foregroundStyle(shown ? Color.primary : .secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(shown ? .isSelected : [])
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
            if plot.spectrum[bin] == 0 { return NSLocalizedString("Spectrum, silent.", comment:"Bench measurement") }
            return String(format:NSLocalizedString("Spectrum, strongest bin %.0f Hz. Shaded device band 50 to 400 Hz.",comment:"Bench measurement"),Double(bin)*3000/384)
        }
        return String(format:NSLocalizedString("Waveform, %.1f milliseconds. Peak %.1f percent at %.1f milliseconds.",comment:"Bench measurement"),plot.seconds*1000,plot.peak*100,plot.peakMS)
    }
    var body: some View {
        VStack(alignment: .leading,spacing: 6) {
            HStack {
                Text(LocalizedStringKey(spectrum ? "Spectrum" : "Haptic waveform")).font(.headline)
                Spacer()
                if spectrum { Text("Device band · 50–400 Hz").font(.caption).foregroundStyle(.secondary) }
                else { Text("3 kHz · 8-bit steps").font(.caption).foregroundStyle(.secondary) }
            }
            Canvas { context, size in
                let w = size.width, h = size.height
                let stroke: CGFloat = contrast == .increased ? 2.5 : 1.6
                if spectrum {
                    context.fill(Path(CGRect(x: w/15, y: 0,width: w*350/750,height: h)),
                                 with: .color(Theme.accent.opacity(0.16)))
                }
                for i in 0...8 {
                    let x = w * CGFloat(i)/8
                    context.fill(Path(CGRect(x: x,y: 0,width: 1,height: h)), with: .color(Theme.separator.opacity(0.65)))
                }
                let values = spectrum ? plot.spectrum : plot.signal
                let peak = max(0.05, spectrum ? (values.max() ?? 0) : max(plot.leftPeak, plot.rightPeak))
                func point(_ i: Int, _ value: Float) -> CGPoint {
                    let v = CGFloat(value/peak)
                    return CGPoint(x: CGFloat(i)*w/CGFloat(max(1,values.count-1)),y: spectrum ? h*(1-0.94*v) : h*(0.5-0.46*v))
                }
                var wave = Path()
                wave.move(to: point(0,values[0]))
                for i in 1..<values.count { wave.addLine(to: point(i,values[i])) }
                context.stroke(wave,with:.color(Theme.accent),lineWidth:stroke+0.6)
                if !spectrum {
                    var steps = Path()
                    steps.move(to: point(0,plot.steps[0]))
                    for i in 1..<plot.steps.count {
                        steps.addLine(to: point(i,plot.steps[i-1]))
                        steps.addLine(to: point(i,plot.steps[i]))
                    }
                    context.stroke(steps,with:.color(.primary.opacity(0.78)),lineWidth:stroke*0.58)
                    let x = (playhead-plot.start)/plot.seconds * w
                    context.fill(Path(CGRect(x:x,y:0,width:1.5,height:h)),with:.color(.secondary))
                }
            }.frame(height: spectrum ? 59 : 80).clipped()
            HStack {
                ForEach(0...4,id:\.self) { i in
                    if i > 0 { Spacer() }
                    Text(String(format: spectrum ? "%.0f Hz" : "%.1f ms",
                                spectrum ? Double(i)*187.5 : 1000 * (plot.start + Double(i)*plot.seconds/4)))
                }
            }.font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plot.channel == .left ? Text("Left") : Text("Right"))
        .accessibilityValue(Text(verbatim: summary))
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
    @State private var job: Task<Void, Never>?
    private var working: Bool { job != nil }

    var body: some View {
        VStack(alignment: .leading,spacing: 16) {
            Text("Bake a Tactile library").font(.title2.bold())
            LabeledContent("Rules", value: rules?.lastPathComponent ?? String(localized:"Current document"))
            Button("Choose Rules…") {
                let panel = NSOpenPanel()
                if panel.runModal() == .OK { rules = panel.url }
            }.disabled(working)
            LabeledContent("Events", value: events?.lastPathComponent ?? String(localized:"Current bench"))
            Button("Choose Events Folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                if panel.runModal() == .OK { events = panel.url }
            }.disabled(working)
            LabeledContent("Library", value: output?.lastPathComponent ?? String(localized:"Choose a new folder"))
            Button("Choose Destination…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Contacts.tactilelibrary"
                if panel.runModal() == .OK { output = panel.url }
            }.disabled(working)
            Text("haptic-composer bake --rules r.hapticrules --events dir/ --library out/")
                .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.red) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") {
                    if let job { job.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button("Bake") { bake() }.keyboardShortcut(.defaultAction).disabled(output == nil || working)
            }
        }.padding(24).frame(width: 450)
            .interactiveDismissDisabled(working)
            .onDisappear { job?.cancel() }
    }

    private func bake() {
        guard let output, !working else { return }
        error = nil
        job = Task { [project, rules, events] in
            defer { job = nil }
            do {
                try await Self.write(project, rules: rules, events: events, output: output)
                finished(output)
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    @concurrent private static func write(_ project: Project, rules: URL?, events: URL?, output: URL) async throws {
        try Task.checkCancellation()
        let recipes = try rules.map { try Project.read(Data(contentsOf: $0)) }
        try Engine.library(current: project, rules: recipes, events: events, output: output)
    }
}
