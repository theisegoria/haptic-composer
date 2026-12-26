# Material press preview

In **Mechanisms**, turn on **Material press**. Pick a material and set the effective radius in mm, indentation per zone in µm and the calibration force in N. The ten rows show the continuous force, requested strength, nearest hardware strength and signed rounding error. These are uncalibrated starting values. Editing, scrubbing and running the offline sweep send no controller effects.

## Test right-trigger resistance

1. Connect a compatible DualSense to macOS and release R2. Open **Test resistance…** in Mechanisms. The sheet lists controllers exposed by [Apple Game Controller](https://developer.apple.com/documentation/gamecontroller/gcdualsenseadaptivetrigger) as a DualSense gamepad. Choose **Refresh** after connecting. If several are present, select one.
2. Choose a gain. Start at the default 25%. **Start 12-second test** is the only action that arms the selected controller. The test requires the trigger to be released and its feedback mode off. The first squeeze requests the ten compiled strengths, each divided by eight and multiplied by the selected gain. The gain changes resistance, leaving the simulated yield force unchanged.
3. Squeeze and release. A breaking press records the crossing and requests off at the next eligible update. A held press keeps the capped resistance. The test sends no stereo vibration or click waveform. Try **Stop test** or Escape during a squeeze. Check that the trigger actually releases.
4. After the test, **Save last test…** writes JSON with the controller product category, date, settings, sampled peak travel, timed events and termination reason. The previous test stays labelled with its original controller, material, gain and time until a new test starts. No report is saved automatically. Feedback mode is read back separately from software requests and can lag. An observed mode supplies no force, latency or tactile preference measurement. Use [paired calibration](Calibration.md) for operator judgments.

The sheet drains a queue of up to 64 controller snapshots when input changes. An 8 ms watchdog also services delayed transitions and checks for missed notifications. Travel at or below 2% counts as released. The 50 ms limit controls feedback requests independently of input sampling. A full queue, delayed input, lost ownership, stop, lost window focus, disconnect, changed press, invalid input or service gap over 250 ms ends the trial. A stop with an outstanding resistance request calls off immediately on the original controller. A disconnected controller, suspended app or stalled event loop can prevent a timely reset. Reconnection never restarts a trial. Only one trial or optional CTactile bench player can run in this app at a time.

The trial checks the entire batch of R2 changes before requesting feedback. If a changed position is invalid, stale or out of order, the trial rejects the whole batch and resets any outstanding resistance. The saved queue high-water mark includes the rejected batch. The input trace includes only accepted changes. Snapshots of unrelated buttons can repeat the same R2 reading with an old timestamp.

The largest service gap includes the interval from the last poll to **Stop test**. If that interval exceeds 250 ms, the report keeps the recorded events and skips replay. The subsequent check for off mode does not extend the input trace.

**Validation scope.** `TriggerTrialTests.swift` and `BufferedTriggerTests.swift` use simulated ports to exercise timing, queue ownership, invalid batches, release and reset behavior, and saved reports. A physical DualSense run remains outstanding.

## Project and export formats

A project with a material press uses the existing JSON document identifier and integer `version` 2. It adds `workbench.press` with the following fields. A project without a press, [continuous states](States.md) or [rule tags](Engine.md#edit-the-bench) still uses version 1. Turning the option off drops the press settings and restores the original manually edited dial. Undo recovers them. The embedded contact-event format is independent and remains at schema 1.

| Field | Meaning |
| --- | --- |
| `kind` | The string `press` |
| `material` | Existing surface ID with modulus in GPa and a Poisson ratio |
| `indenterRadiusM` | Effective radius in metres |
| `travelToDepthM` | One step in metres or a ten-element array of absolute depths in metres |
| `calibrationForceN` | Force that maps to strength 8 |
| `yieldForceN` | Optional force threshold in newtons |
| `onYield` | `break` or `hold` |

Use `haptic-composer press Examples/Sample.hapticrules --material wood` to inspect a stock preview, or `haptic-composer press path/to/edited.hapticrules` for the saved settings. The `trigger` command and library export write the static ten-zone strengths as a schema 1 Tactile effect. The exported static effect cannot by itself simulate a changing press. The [profile batch](Profiles.md) can add a finite clip of the fracture and click for each breaking material.

## Nonlinear travel

Enable **Custom travel** in Mechanisms. Use **Ease in** to make the early zones shallower or **Even steps** to distribute the existing end depth uniformly. Edit each depth in micrometres. Adjacent depths can be equal. The editor clamps edits to the neighbouring range. Disabling the table keeps the end depth and uses its average step. Use **Run offline sweep** to see the curve, yield and release times for a simulated press.

A table starts at exactly zero, never decreases and ends between 9 nm and 90 mm. Malformed tables are rejected. Values interpolate linearly in depth between zone centres, before the force calculation. Projects with a scalar step keep their original bytes. Table projects use the v2 press key with an array value. Earlier readers expecting a number reject these documents. Save a linear copy to exchange with those versions.

```sh
cli=.build/release/haptic-composer
mkdir -p build
out=$(mktemp -d "$PWD/build/press.XXXXXXXX")
"$cli" press Examples/Press.hapticrules --material wood \
  --depths-um 0,2,7,16,29,49,75,106,141,180 --yield-n 450 --on-yield break \
  --out "$out/Curve.hapticrules"
"$cli" press-sweep "$out/Curve.hapticrules"
"$cli" press-sweep "$out/Curve.hapticrules" --on-yield hold
"$cli" press "$out/Curve.hapticrules" --step-um 20 --yield-n 0 --out "$out/Linear.hapticrules"
```

The sweep runs a 1 kHz control loop with one second of travel, 100 ms fully pressed, one second of release and 100 ms at rest. It advances the 3 kHz actuator engine in memory and uses an accepting mock transport. The sample reports the curve at 1 ms. It crosses 450 N at 558 ms and requests off at 559 ms. Hold keeps resistance capped and releases at 2,100 ms. The reported forces are uncapped predictions from the material model.

## Host processing

To create a new v2 project from a v1 file, run `haptic-composer press Examples/Sample.hapticrules --material wood --out build/Press.hapticrules`. The output path must be unused. The original file is preserved. The zone report goes to standard output.

If the source keeps history, the copy retains its links and records the press change as one undoable edit. Plain projects stay plain. Use [history extract](STUDIO_PROJECT.md) to remove private undo data before sharing.

With indentation d and radius R, the rigid sphere approximation uses F = 4 E √R d¹·⁵ / (3 (1 − ν²)). E is in pascals. Clamp 8 F / calibrationForceN to 0…8, then round to the nearest supported strength in 1…8. Residual is compiled minus requested strength. A fully released mechanism sends an independent off state.

Initialise one zeroed `hc_press_state` per contact. Call `hc_press_update` with monotonic milliseconds, a normalised position, a ten-byte strength array, the zone-nine force and a yield policy. Pass zero force threshold to disable yielding. Poll until the off state is delivered. The host consumes returned flags and submits any controller reports through its own adapter. Identical reports are coalesced. A 50 ms minimum interval is an initial offline setting. Respect the device's actual limit if longer.

A breaking press emits fracture and detent flags once, then requests off on the next eligible update. Release rearms it. A held press caps the force at yield without emitting a break. The C state machine uses caller-owned storage and does no device I/O. Real controller calibration and transport timing remain open.

## Delivering reports

For the integrated path, zero one `hc_press_host` per trigger and initialise a director. Call `hc_press_dispatch` on the director’s owner thread. Pass the raw force at the final depth and the already compiled ten strengths. Supply the metre table or NULL for a linear step. A synchronous callback receives a ten-byte curve, or NULL for off. Copy the curve before returning. Return 1 only after accepting the report. A failed attempt returns `HC_PRESS_BUSY` and consumes the minimum interval. An undelivered release is retained and takes priority over a new press. Continue polling even at zero travel until the host reports inactive with no pending off.

Dispatch schedules one fracture and one detent internally at break. Avoid firing the flags a second time. The legacy `hc_press_update` entry point still leaves voice scheduling to the caller. The adapter has no device discovery or transport implementation. A host must supply its own nonblocking sender and device-specific interval.

Run `./script/check_press_host.sh` for the standalone C99 mock. It exercises 100 presses in each mode at 1 kHz, rejects every seventh submission starting with the first and checks the 50 ms interval after rejections too. Both modes delivered 100 curves and 100 releases after 34 busy reports. Break emitted 100 fracture and click pairs. Hold emitted none. The script checks the compiled object for direct allocation, lock and I/O imports. This check does not cover host callbacks or transitive system library internals. The Swift reference test compares 1,000 intermediate forces to a separate power calculation.

## Compare settings

Set **Full resistance** with `press --full-force-n` and **Yield click** with `--click-level`. The optional `workbench.press.yieldClickLevel` is a detent level from 0.01 to 1 with a default of 0.45. It affects a breaking press in the offline sweep and a [baked yield clip](Profiles.md#tactile-library-contents). The static trigger has no actuator waveform and the timed controller trial only requests resistance.

For a custom detent in the integrated C host, use `hc_press_dispatch_tuned`. Pass the level after the report interval and before the callback. It schedules the detent once. `hc_press_dispatch` remains available with its original 0.45 level.

[Paired calibration](Calibration.md) compares two material force scales and two isolated detent levels. A host using the lower-level `hc_press_update` can call `hc_fire_yield_click` once on `HC_PRESS_CLICK`. It affects the haptic stream only. A host still needs its own verified implementation of adaptive-trigger switching and release.

## Review recorded travel

Choose **File → Review Trigger Sweeps…** to open an iPhone `.hapticreview` bundle without updating benchmark history. The app and CLI validate the manifest, listed files, hashes and sample ranges before showing any records. Neither starts a trial or searches for controllers.

Run from the mounted disk image. When working in a source checkout, set `cli` to the path of the built `haptic-composer` executable instead.

```sh
cli="Command Line/haptic-composer"
"$cli" inspect-review Tests/KitTests/Fixtures/replay.hapticreview
"$cli" inspect-review Tests/KitTests/Fixtures/replay.hapticreview --json
```

Select a sweep to see its controller, trigger side, gain, number of populated zones, duration and longest interval between samples. Duration spans the first through last recorded sample, including gaps. A sweep with one sample has zero duration. Sweeps are sorted by start time and then by ID. The table assigns each sample to the nearest design point on the same 0/9 through 9/9 scale used in the press editor. Midpoints go to the higher zone. A held position contributes each recorded sample, so the averages describe samples rather than elapsed time.

**Design** is the requested resistance before gain. Finger and arm columns are mean normalized positions. **Mean difference** is the signed finger position minus arm position. **Peak difference** is the largest absolute difference for any one sample. An empty zone displays a dash and its JSON object omits the optional travel fields. Empty zones never contribute invented zeros.

The recorded arm position describes controller state. These differences cannot establish resistance in newtons, physical actuation delay or a user preference. The included recording is synthetic. Actual pull and release tests remain outstanding.

## Compare pull and release

Open [Press.hapticrules](../Examples/Press.hapticrules). Choose **Bake → Compare Trigger Sweeps…** and select [Travel.hapticreview](../Examples/Travel.hapticreview). Other projects need **Material press** enabled in Mechanisms. To examine travel on its own, choose **File → Review Trigger Sweeps…**.

1. In **Recorded travel**, inspect zones 1 through 8. Each has two samples with a mean difference of zero.
2. In **Pull & release**, the very same zones have a mean of +0.0625 on the pull and −0.0625 on release. The signed separation is +0.125. Opposite offsets cancelled in the combined mean. Zones 0 and 9 only have one direction, so their separation is missing.
3. **Predicted strengths** shows the recorded design next to the open project's static right-trigger settings before gain. The values 1–8 are the same integers as the compiled trigger file. They predict requested settings only. The phone's recorded travel, gain and pre-gain design remain separate. No comparison infers a physical force from a position.
4. Optionally use **Choose Session…** to read a [completed calibration folder](Calibration.md#apply-a-preference) containing `plan.json`, its digest, numbered pairs and answers. **Saved preferences** compares all four choices with the project. It shows which settings are unavailable and why. A rehearsal, tie or incomplete comparison cannot supply a candidate. Approximate host votes are excluded. An unfinished session cannot reveal the alternatives.
5. Return to **Predicted strengths** to preview only a compatible material-resistance change. The difference column subtracts the project's compiled strength from the proposed strength at each zone. Different full-resistance settings can round to the same integer. Yield clicks, heartbeat carrier and pulse gap leave this static curve unchanged.

Opening a new review clears the loaded session. The comparison uses the project snapshot from when the sheet opened. Reopen it after editing. **Copy Report JSON** copies the whole review, including its capture ID, phone description and clip metadata. Check those fields before sharing. The session folder, individual votes and operator model are omitted. Use **Paired Calibration…** separately to apply any eligible choices.

### Command line

```sh
cli=.build/release/haptic-composer
review=Examples/Travel.hapticreview
rules=Examples/Press.hapticrules
"$cli" inspect-review "$review" --directions
"$cli" inspect-review "$review" --rules "$rules" --json
```

To compare a completed session, append `--session /path/to/session` to the last command. This reads the original folder, not an exported results summary. The rules file may include project history. The comparison uses its current revision. All commands above are read-only and never connect to a controller.

- Without `--directions` or `--rules`, the original text and JSON stay unchanged. With either flag, each sweep includes a `directional` report. Use the zone IDs to join it with the pooled statistics.
- The first sample has unknown direction. Each following sample uses the change in recorded finger position from the preceding sample. A positive change counts as pull, a negative change as release and exact equality as held. No noise filter is applied. A repeated timestamp or gap over 100 ms marks the arriving sample unknown. Classification resumes from it. The 100 ms cutoff is an analysis convention, not a device timing measurement.
- Each sample enters exactly one direction in its arrival zone. The example contains nine pull samples, nine release samples, one held sample and three unknowns, including a duplicate time and a 250 ms gap. `pullMinusRelease` is available only if both means exist. This compares sample means at nearby positions, without speed matching or a claim of physical hysteresis.
- `--rules` adds `predicted.current`. Compare `triggerSHA256` with any nonempty `clipSHA256` to check whether the referenced file bytes match the current static trigger export. A matching hash cannot prove how a device performed. The bundled exercise has no source clip hash. A different or absent hash leaves the project usable as a separate reference.
- `predicted.preferences` comes from the separate session. Only an applicable material choice adds `predicted.proposed` and zero-based `changedZones`. An empty array means that quantization produced identical strengths. An absent array means no change was proposed.

**Example check.** With the bundled rules, the ten predicted strengths are `[1, 1, 1, 2, 2, 3, 5, 6, 7, 8]`. A direct `trigger` export matched these values and the reported SHA-256. The SwiftPM debug and release tools, standalone Xcode tool and app's embedded tool produced byte-identical comparison JSON. A completed rehearsal blocked all four choices. These checks used synthetic data without a controller.

## Review a saved trigger test

The Mac writes `Right-trigger.json` when you choose **Save last test…** after a test ends. This differs from the iPhone's `.hapticreview` bundle. You can inspect a saved test offline without connecting a controller, importing benchmark history or changing your project.

1. Open [Press.hapticrules](../Examples/Press.hapticrules) and choose **Bake → Review Saved Trigger Test…**. Use **Choose Test…** to open the [synthetic test](../Examples/Right-trigger.json) or your own report.
2. **Recorded requests** shows the original host times. The example has four requests. Three have an observed mode change, with readbacks of 11, 24 and 21 ms. The request at 121 ms was superseded at 183 ms. A change at 192 ms was too late to count toward it. The off transition at 204 ms belongs to the request at 183 ms.
3. **Model · saved settings** replays the five input changes using the original material and press. The predicted off request after yield is at 58 ms. The original host serviced the request at 63 ms. The model's regular ticks illustrate how service cadence affects event timing.
4. **Model · current project** uses the same input with the settings from when the sheet opened. In the example the saved 1,400 N yield threshold produces one modeled yield. The project has no yield threshold. Edit the project and reopen the sheet to compare another setup. Without Material press enabled, the saved model remains available.
5. **Copy Report JSON** copies a `haptic.trigger-review.v1` summary containing the recorded event times and travel, available readback information, modeled events and material identifiers. The input report remains unchanged. The summary omits the controller product, absolute start date, raw input stream and file paths. Review it before sharing.

### Command line

```sh
cli=.build/release/haptic-composer
trial=Examples/Right-trigger.json
"$cli" inspect-trial "$trial"
"$cli" inspect-trial "$trial" --rules Examples/Press.hapticrules --require-replay --json
```

`--rules` uses the current history revision and requires a material press. `--json` emits the same summary as the sheet. Without that flag, the command prints recorded events and simulated timelines. `--require-replay` exits unsuccessfully if the file is valid for inspection but cannot support a replay. Neither form starts a trial or writes a history entry.

**Timing and limits.** A readback interval ends at a recorded matching mode change while the request was current. A later request without an intervening match supersedes the earlier one. A final unmatched request remains unobserved. The median and maximum exclude both categories. A mode change is a software observation. It does not establish actuation delay, applied force or how the trigger felt.

The input file must be a regular JSON file no larger than 8 MiB. The reader checks its header, physical settings, normalized strengths, counts, chronology, input ranges and readback attribution. A partially written timing block is invalid. Earlier v1 reports without any timing block still show recorded events. Replay is withheld for truncated input, invalid service coverage, interruption, queue saturation, an unfinished reset check or an out-of-bounds duration. A normal timeout may arrive up to one 250 ms service interval late. The model never runs past 12,000 ms. A long interval between changes alone can represent a steady hold.

The model starts released and retains each position until the next change. Multiple changes in one host millisecond are processed in their original order, including brief releases. It uses the saved host times, without trying to reconstruct the controller clock. Strengths are the ten compiled values before gain. With an active request still outstanding, stopping the model emits a reset event. The original readbacks are never treated as model results.

For the same behavior in a portable host, start with a zeroed `hc_press_state` and call `hc_press_predict` on each tick or same-tick input change. Pass ten depth samples for custom travel or `NULL` for the linear case. It returns the same press flags used by the integrated host with an accepting transport. It has no director, output callback or device access. The host chooses how to handle those flags and remains responsible for release.

### Offline repeatability

The synthetic host covered 48,004 decisions across four 12-second sequences with linear and quadratic travel, each using both hold and break. All predicted flags matched the integrated host with an accepting sink. Both breaking sequences yielded six times. The first crossing occurred at 630 ms for linear depth and 793 ms for the interpolated quadratic table. Neither hold sequence yielded. No samples were sent to a physical controller. The mock recording produced identical review JSON through the SwiftPM debug and release builds, standalone Xcode command and embedded command.

## Trigger trial signal report

The optional saved JSON keeps the `haptic.trigger-trial.v1` event and setting fields. Additional timing fields are additive. Readers may ignore them. No record is written until the operator explicitly saves an ended test. No serial number, player ID or absolute controller clock is stored.

- `inputSource` identifies direct samples or queued controller snapshots. `inputs` contains each change in normalised travel with the host's elapsed `ms`, source and, for a queued change, milliseconds from the first R2 timestamp and the platform's last-value latency in milliseconds. That latency is a lower bound. It excludes some controller and transport delay. Multiple edges can reach the host within one millisecond. A fallback sample has no device timestamp.
- `pressedEdges` and `releasedEdges` count crossings of the 2% rest threshold. `queueHighWater` is the largest drained batch including other buttons. `maxServiceGapMS` measures the largest interval between calls to the trial. A full batch is treated as a possible lost input. The trial ends before using it. Input detail is bounded to 16,384 changes. `omittedInputs` counts additional changes. Summary counts continue.
- `requests` records each software feedback or off request. Its optional `observedAfterMS` is the elapsed host time to the first matching **change** in mode while the request was current. A superseded or unobserved request has no such number. `modeChanges` records the initial off state and subsequent observed mode transitions, including late ones. `lastReadbackMS` may exceed `elapsedMS` during the bounded passive reset check. Controller readback can lag, and changes between observations can be missed. These values are not transport acknowledgements, physical actuation times or force measurements.
