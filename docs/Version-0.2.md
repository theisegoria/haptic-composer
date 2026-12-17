# Haptic Composer 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `haptic-composer` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Author resistance and continuous haptic states

The [current bench](Engine.md) renders five contact kinds, offers a ten-zone dial and exports Tactile documents. `Runtime/hc.h` defines 16 voices, five buses and a 3,000-frame/s signed stereo stream. The optional controller adapter is separate from the standard build. Keep these features usable offline without a connected device. The host supplies gameplay inputs, the controller adapter owns device transport and sound remains outside this renderer. All perceptual settings start as uncalibrated proposals.

### 0.2-P0-1 · Press resistance

**Source preview available.** The [press guide](Press.md) covers scalar steps, custom depth tables, the host callback, bounded retries and offline 1 kHz sweeps. The standard app includes a timed right-trigger trial and a JSON report. [Saved test review](Press.md#review-a-saved-trigger-test) separates recorded mode transitions from a 1 kHz replay under the original and current press settings. Physical controller timing and calibration remain open.

Extend the material and mechanism compiler in `Workbench.swift` and `Pattern.swift` after establishing a validated adapter for changing effects. Add a `press` action to the v2 rules with `indenterRadiusM`, `travelToDepthM` as a scale or table, `calibrationForceN`, optional `yieldForceN` and `onYield`. Keep the embedded event input’s separate `schemaVersion` compatible with existing fixtures.

- Convert `SurfacePreset.modulusGPa` to pascals and use `poisson` to evaluate the ten depth samples with `F = 4 E √R δ^1.5 / (3 (1 − ν²))`. Map the calibration force to strength 8. Show the continuous curve, compiled strengths 1–8 and per-zone residuals. Report missing physical fields by name.
- With `break`, crossing yield emits a single fracture and detent, then switches off at the next eligible update. Latch until release. With `hold`, cap resistance at yield. Coalesce identical effects and start with a minimum interval of 50 ms, subject to the adapter’s documented limit.
- Check force against a separate calculation to 0.000001 relative error before quantisation, with exact zero at rest. Require non-decreasing resistance with increasing modulus across presets. Sweep both yield modes at 1 kHz and verify event counts, the off transition and at most one effect change per interval. Instrument the processing path for zero locks and allocations.

### 0.2-P0-2 · Heartbeat, breathing and proximity

**Implemented preview.** The [state mixer](States.md) offers three continuous voices, impact attenuation, a bounded single-owner queue, bench controls and finite sampled exports. The fixed monotone proximity mapping stays the default. Optional [proximity curves](States.md#proximity-curves) are editable in the bench, saved in the project and used by every export. Rules accept a [tag condition](Engine.md#edit-the-bench) matched against event tags. `hc_director_post_contact` puts contacts in the [same queue](States.md#runtime) as state updates, and the offline bench uses it. Physical calibration remains open.

Add a bounded host event ring, overflow counters and ducking to `Runtime/hc.c` before exposing `hc_director_post_state`. Keep one persistent voice per state alongside the 16 contact slots. Save `states` and a separate `state` gain in `buses`. Use only host-provided parameters.

- Heartbeat uses paired 40–60 Hz haptic pulses with a stronger first pulse, fractional gap, strength, BPM and seeded irregularity. Apply rate changes on the next beat. Breathing uses rate and depth to swell filtered actuator noise during inhalation and soften it on exhalation.
- Proximity maps closeness from 0 to 1 to increasing rate and strength. Pan by relative bearing. Begin with one curve set and a rule `tag` condition. Allow impacts to duck states by 6 dB for 150 ms, restore the gain and release stopped voices over 5 ms.
- Verify zero-jitter timestamps against a 48 kHz reference within one reference sample. Separately check conversion to the existing 3 kHz output grid. Pin seeded jitter, test 60→140 BPM against the measured continuity bound, verify monotonic proximity and measure gain recovery. All three states plus 16 impacts must stay within ±1 before quantisation and produce identical output for block sizes 32, 64, 256 and 480.

### 0.2-P1-1 · Preview and bake

**Contact sequence editing.** The [sequence editor](Engine.md#edit-a-contact-sequence) and offline event import and export commands support all five contact types. The native sheet shows the runtime queue and voice counts before applying a draft. Physical response and latency remain separate checks.

**Start planning.** The [delay-limited planner](Engine.md#plan-starts-with-a-delay-limit) previews fixed state crossings, onset changes, queue and voice use for an explicit delay budget. It reports floating-point scope changes separately from quantized actuator values. The app and CLI use the same offline checks. Saving a replacement sequence requires a separate action.

**Source preview available.** The [profile batch](Profiles.md) exports isolated state clips at fixed parameters and static trigger curves per material. Equal requests reproduced all 24 sample files byte for byte. CTactile loaded each pattern and trigger offline. An optional [yield clip](Profiles.md#tactile-library-contents) per breaking material carries the fracture and click from the offline sweep. The offline SDK also decoded the tuned example’s trigger, 6,603-frame yield clip and 12,000-frame heartbeat. Physical calibration and trigger switching on a controller remain open.

Once both runtime paths work, add **Press** in Mechanisms for material, indenter, yield, force, compiled effect and residual. Add **States** in Bench for live scalars, waveforms and spectra. Extend `haptic-composer bake` with per-material `.tactiletrigger` profiles and fixed `.tactilepattern` samples including 60, 90 and 140 BPM. Use only validated format fields and label finite clips if looping is unavailable. Require byte-identical repeat bakes, file validation and working panels without the optional SDK. Report SDK checks and physical playback separately.

### 0.2-P2-1 · Human calibration

**Preparation, recording and selective application are available.** [Paired calibration](Calibration.md) uses deterministic balanced order for all four comparisons. Rehearsal remains separate from operator reports with a date, controller model and explicit confirmation. The sheet and CLI emit static trigger curves and signed actuator data for a compatible host. Authors can [apply individual preferences](Calibration.md#apply-a-preference) to matching settings in a single edit. Neither performs device I/O. Physical playback, actual comparisons by people and device measurements remain open.

## Shared suite work

Transport, benchmark and history code comes from the local `studio-suite` project. This tool includes its own copies and builds independently.

### 0.2-S1 · Local live link

**Available in the source preview.** [Studio Link 1.0](STUDIOLINK.md) supports `.hapticrules` documents, which can include the original events. Use the toolbar, the 500 ms send-on-save option or `haptic-composer link send`. [Pinned files](../script/studio-link-1.0.sha256) cover the Swift sender, editor integration, C99 receiver and checks. Review embedded input data before sending a document. Sending never starts hardware playback.

The shared test host saw 1,000 ordered tickets from two senders. A separate test exercised 1,000 process exits at 28 points in publication, including incomplete temporary writes. No committed payload was missing or had an incorrect CRC. The 60 Hz polling test measured about 9 ms median and 20 ms maximum from the start of the marker rename to a returned ticket on this Mac. This excludes export and any subsequent host work. No allocator callbacks or direct header allocations were detected after opening. System library internals were outside the measurement.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. Additional metrics and long-duration gates remain proposed.

Add `haptic-composer bench [--gate cpu|gpu|long] [--out file]`. Record synthesis time and output peaks, director load and overruns, beat timing, quantisation residuals, rate limiting, dropped reports and separately identified hardware observations. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The standalone `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Project history

**Available in the source preview.** The [portable project format](STUDIO_PROJECT.md) stores an optional versioned history block in each `.hapticrules` document. The window’s undo manager and `haptic-composer history` operate on the same saved cursor. The first edit offers to keep history. File links use relative paths and SHA-256 checks. Editing after undo discards the redo branch.

Change a material, a rule gain or the press setup. Send to Game omits saved history from the rules it publishes.

The local history covers edits that change the document. A separate CLI export or training run is independent. Record an external model or dataset explicitly with a file or manifest reference. Updating a reference is an undoable action. The linked asset stays intact.

## Migration and release evidence

The history schema has its own version. Existing readers still see their usual fields and tool format version. Test each reader against the included plain sample and an upgraded copy. Older writers can drop unknown fields on save. To keep the original project, use `history extract --original` with a fresh output path. For an inspection folder, use `history unpack`.

Run `./script/test_history.sh` for CLI checks or pass both the new and old executable paths to compare readers. Run `STUDIO_HISTORY_LONG=1 swift test -c release --filter projectHistoryReplay` for 1,000 sequences of 50 edits. Each sequence checks intermediate payloads through undo, redo and reopening. The short suite checks corruption, partial journal recovery, pruning and unchanged source files after failed edits. The shared sources and tests are pinned in `script/studio-project-1.0.sha256`.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
