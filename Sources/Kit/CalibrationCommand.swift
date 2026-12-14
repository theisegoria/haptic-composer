import Foundation

extension CalibrationSession {
    private var status: String {
        var lines = [plan.mode == .rehearsal ? "Rehearsal only. No operator preferences." :
                        "Operator reports only. No device verification.",
                     "Started \(plan.createdAt.ISO8601Format()) · \(plan.controllerModel ?? "No controller")",
                     "\(completed)/\(count) responses · \(plan.material.name)"]
        if let nextAxis {
            lines.append("Trial \(completed+1) · \(nextAxis.label)")
            lines.append(prepared ? "Pair available in \(pairFolder.lastPathComponent). No device output." :
                                    "Use calibrate pair to prepare the alternatives.")
        } else {
            lines.append("Complete. Use calibrate finish to export the report.")
        }
        return lines.joined(separator:"\n")
    }

    static func command(_ args: [String]) throws -> String {
        let usage = StudioError(Engine.help)
        guard args.count >= 3, !args[2].isEmpty else { throw usage }
        func url(_ path: String) -> URL { URL(fileURLWithPath:path) }
        var options = [String:String](), flags = Set<String>()
        var i = 3
        while i < args.count {
            let key = args[i]
            if key == "--operator" || key == "--felt-both" {
                guard flags.insert(key).inserted else { throw usage }
                i += 1
            } else {
                guard i+1 < args.count, options[key] == nil, !args[i+1].isEmpty, !args[i+1].hasPrefix("--") else { throw usage }
                options[key] = args[i+1]
                i += 2
            }
        }
        if args[1] == "start" {
            guard flags.isSubset(of:["--operator"]),
                  Set(options.keys).isSubset(of:["--model","--material","--seed","--repetitions","--out"]),
                  let out = options["--out"], let repeats = Int(options["--repetitions"] ?? "4"),
                  let seed = UInt32(options["--seed"] ?? String(UInt32.random(in:0...UInt32.max))) else { throw usage }
            let project = try Project.read(Data(contentsOf:url(args[2])))
            let plan = try CalibrationPlan(project:project,material:options["--material"],
                mode:flags.contains("--operator") ? .operatorReported : .rehearsal,
                model:options["--model"],seed:seed,repetitions:repeats)
            return try Self.create(plan,at:url(out)).status
        }
        let run = try Self(opening:url(args[2]))
        switch args[1] {
        case "review", "apply":
            let review = args[1] == "review"
            guard flags.isEmpty, options.count == (review ? 1 : 3),
                  let source = options["--rules"] else { throw usage }
            var history = try HistoryTimeline(data:Data(contentsOf:url(source)),tool:Studio.cli)
            let project = try Project.read(history.current)
            if review {
                return String(decoding:try encode(run.adjustments(for:project)),as:UTF8.self)
            }
            guard let list = options["--axes"], let out = options["--out"],
                  url(out).pathExtension == Studio.projectExtension else { throw usage }
            let names = list.split(separator:",",omittingEmptySubsequences:false)
            let axes = Set(names.compactMap { CalibrationPlan.Axis(rawValue:String($0)) })
            guard axes.count == names.count else { throw usage }
            let updated = try run.applying(axes,to:project)
            try history.record(updated.encoded(),op:"Apply Calibration Preferences")
            try history.encoded().write(to:url(out),options:.withoutOverwriting)
            return "Applied \(axes.count) operator preferences to \(out). The source and session are unchanged."
        case "pair" where args.count == 3: return try run.preparePair().status
        case "status" where args.count == 3: return run.status
        case "answer":
            if let file = options["--from-file"] {
                guard flags.isEmpty, options.count == 1 else { throw usage }
                let saved = try run.record(answerFile:url(file))
                guard let host = saved.lastHostedAnswer else { throw usage }
                let percent = Int((host.gain*100).rounded())
                return "Recorded trial \(saved.completed) from \(host.app): \(host.fidelity.rawValue), gain \(percent)%.\n"
                    + saved.status
            }
            guard flags.isSubset(of:["--felt-both"]),options.count == 2, let raw = options["--choice"],
                  let choice = Choice(rawValue:raw), let trial = Int(options["--trial"] ?? "") else { throw usage }
            return try run.record(trial:trial,choice:choice,feltBoth:flags.contains("--felt-both")).status
        case "finish":
            guard flags.isEmpty, options.count == 1, let out = options["--out"] else { throw usage }
            try run.exportResults(to:url(out))
            let apart = run.approximateAnswers
            return "Saved \(run.plan.mode.rawValue) report to \(out)/results.json. No project changes."
                + (apart == 0 ? "" : "\n\(apart) approximate host answers are reported apart and select nothing.")
        default: throw usage
        }
    }
}
