# Haptic Composer 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `haptic-composer` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Author resistance and continuous haptic states

The [current bench](Engine.md) renders five contact kinds, offers a ten-zone dial and exports Tactile documents. `Runtime/hc.h` defines 16 voices, five buses and a 3,000-frame/s signed stereo stream. The optional controller adapter is separate from the standard build. Keep these features usable offline without a connected device. The host supplies gameplay inputs, the controller adapter owns device transport and sound remains outside this renderer. All perceptual settings start as uncalibrated proposals.

### 0.2-P0-1 · Press resistance

**Implemented subset.** The [offline preview](Press.md) supports a scalar depth step, a saved press action, static export and C update flags. A host still needs to consume those flags. Device timing, calibration, tabulated depths and adapter behaviour remain to be measured.

Extend the material and mechanism compiler in `Workbench.swift` and `Pattern.swift` after establishing a validated adapter for changing effects. Add a `press` action to the v2 rules with `indenterRadiusM`, `travelToDepthM` as a scale or table, `calibrationForceN`, optional `yieldForceN` and `onYield`. Keep the embedded event input’s separate `schemaVersion` compatible with existing fixtures.

- Convert `SurfacePreset.modulusGPa` to pascals and use `poisson` to evaluate the ten depth samples with `F = 4 E √R δ^1.5 / (3 (1 − ν²))`. Map the calibration force to strength 8. Show the continuous curve, compiled strengths 1–8 and per-zone residuals. Report missing physical fields by name.
- With `break`, crossing yield emits a single fracture and detent, then switches off at the next eligible update. Latch until release. With `hold`, cap resistance at yield. Coalesce identical effects and start with a minimum interval of 50 ms, subject to the adapter’s documented limit.
- Check force against a separate calculation to 0.000001 relative error before quantisation, with exact zero at rest. Require non-decreasing resistance with increasing modulus across presets. Sweep both yield modes at 1 kHz and verify event counts, the off transition and at most one effect change per interval. Instrument the processing path for zero locks and allocations.

### 0.2-P0-2 · Heartbeat, breathing and proximity

**Implemented preview.** The [state mixer](States.md) offers three continuous voices, impact attenuation, a bounded single-owner queue, bench controls and finite sampled exports. This version uses a fixed monotone proximity mapping. Editable proximity curves, tag conditions, a unified queue for contact and state updates and physical calibration remain open.

Add a bounded host event ring, overflow counters and ducking to `Runtime/hc.c` before exposing `hc_director_post_state`. Keep one persistent voice per state alongside the 16 contact slots. Save `states` and a separate `state` gain in `buses`. Use only host-provided parameters.

- Heartbeat uses paired 40–60 Hz haptic pulses with a stronger first pulse, fractional gap, strength, BPM and seeded irregularity. Apply rate changes on the next beat. Breathing uses rate and depth to swell filtered actuator noise during inhalation and soften it on exhalation.
- Proximity maps closeness from 0 to 1 to increasing rate and strength. Pan by relative bearing. Begin with one curve set and a rule `tag` condition. Allow impacts to duck states by 6 dB for 150 ms, restore the gain and release stopped voices over 5 ms.
- Verify zero-jitter timestamps against a 48 kHz reference within one reference sample. Separately check conversion to the existing 3 kHz output grid. Pin seeded jitter, test 60→140 BPM against the measured continuity bound, verify monotonic proximity and measure gain recovery. All three states plus 16 impacts must stay within ±1 before quantisation and produce identical output for block sizes 32, 64, 256 and 480.

### 0.2-P1-1 · Preview and bake

**Source preview available.** The [profile batch](Profiles.md) exports isolated state clips at fixed parameters and static trigger curves per material. Equal requests reproduced all 24 sample files byte for byte. CTactile loaded each pattern and trigger offline. Physical calibration and dynamic yield playback remain open.

Once both runtime paths work, add **Press** in Mechanisms for material, indenter, yield, force, compiled effect and residual. Add **States** in Bench for live scalars, waveforms and spectra. Extend `haptic-composer bake` with per-material `.tactiletrigger` profiles and fixed `.tactilepattern` samples including 60, 90 and 140 BPM. Use only validated format fields and label finite clips if looping is unavailable. Require byte-identical repeat bakes, file validation and working panels without the optional SDK. Report SDK checks and physical playback separately.

### 0.2-P2-1 · Human calibration

After controller playback is verified, run paired comparisons for calibration force, yield click, heartbeat carrier and pulse gap. Save the date, controller model and chosen settings locally. Mark a setting measured only after a person has tested it on that controller.

## Shared suite work

Define the three contracts first in a proposed `studio-suite` package with a C99 header, Swift utilities and conformance vectors. Pin each imported file by version and SHA-256. Test the vendored vectors here so this project can build independently. The work below is part of this tool’s 0.2 scope.

### 0.2-S1 · Local live link

Send `hapticrules` for validated `.hapticrules` as presentation data. Send a standalone runtime copy with no history or authoring references. Add **Send to Game**, a channel picker, the last acknowledgement and optional send-on-save with a 500 ms debounce. Expose `haptic-composer link send <asset> --channel <name>`. Use a watched `StudioLink/<channel>` folder in per-user Application Support, with no network or socket. Aim for a visible change within one second.

Specify `STUDIOLINK.md`. Flush and atomically rename the staged asset before publishing its ticket the same way. Use sorted JSON `studiolink.ticket` schema 1 with sender identity, monotonically increasing 64-bit `seq`, tool and version, `assetKind`, stable `assetId`, relative path, byte count, CRC32, format version and authority. Retain at most 32 tickets per asset, removing only sender-owned data. The single-threaded `studiolink.h` receiver has no global state and exposes `sl_open`, `sl_poll` and `sl_ack`. The host validates the asset, chooses a frame boundary and returns applied or rejected with a reason. Only the authoritative host may accept simulation changes.

Test 1,000 tickets across two senders in per-sender order and 1,000 interrupted writes with zero incomplete published assets. Require rejection acknowledgements for CRC and version errors, bounded offline retention and no allocations after warm-up. Measure rename-to-poll latency at 60 Hz against a 100 ms target and report idle polling cost.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. Additional metrics and long-duration gates remain proposed.

Add `haptic-composer bench [--gate cpu|gpu|long] [--out file]`. Record synthesis time and output peaks, director load and overruns, beat timing, quantisation residuals, rate limiting, dropped reports and separately identified hardware observations. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The proposed `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Project envelope and persistent undo

The current `.hapticrules` is a flat JSON file. Keep its extension and embedded inputs. On first upgraded save, explain the change once and retain the original. Propose `version` 2 with an inline `suite` block and a project-specific companion directory for history and derived files. Define copy, rename and recovery behaviour before enabling migration. Keep export files independent of this directory.

Specify `STUDIO_PROJECT.md` with `studio.project` schema 1, project UUID, tool, tool format version, creating version and references by kind, role, relative path and SHA-256 of the file or folder manifest. Use CryptoKit for hashes. Identify stale references and offer explicit relinking.

Journal material changes, rule edits, mechanism strokes, press profiles, state curves and bus gains. Preserve the standalone rules format when sending or baking. Store sequence, operation, parameters and before/after hashes in `history/journal.jsonl`, deduplicated bytes in `history/objects/<sha256>` and position in `history/head.json`. Integrate the window’s UndoManager and `haptic-composer history list|undo|redo|verify`. Verify by replaying from the oldest retained step. Editing after undo discards redo. Prune oldest images first at a default 2 GB budget. Undo changes pointers only for training runs and never removes datasets or exports.

Run 1,000 sequences of 50 edits covering at least five real operation kinds. Require byte-exact initial and final states after undo and redo across relaunch. Warn and ignore a torn final line, detect altered content and retain exact replay within the pruned range.

## Migration and release evidence

Write format specifications before changing writers. Generate small golden fixtures with the existing project and asset writers. Load them in new readers, check equivalent results with optional sections absent and reject malformed lengths and unsupported versions. `Project.read` in [Types.swift](../Sources/Kit/Types.swift) uses version 2 for material presses and state mixes. Projects without either option remain at version 1. Document the old reader’s rejection of a v2 project in a migration test. Provide and reopen a v1-compatible copy for representable content. Warn before omitting unsupported features.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
