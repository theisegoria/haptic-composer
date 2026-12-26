# Paired controller calibration

**Offline rehearsal is the default.** The sheet and CLI prepare controller files, record responses and compare preferences. Neither starts a device, requests permission, reads health data or sends audio. This is true even with the optional CTactile adapter. No physical test or human observation is included.

A separate compatible controller host is required to try the alternatives. The standard bench Play button is a visual preview. The optional Bluetooth bench player does not apply adaptive-trigger profiles. Check the host's device transport independently before collecting observations. Use one controller, the same host and unchanged gain for both alternatives. Skip a pair if either output cannot be verified or felt.

## In the app

1. Choose **Bake → Paired Calibration**. Select a material and an even number of pairs per comparison. Four pairs per comparison produces 16 trials. The order seed lets you repeat a schedule.
2. Start in **Offline rehearsal** to check the workflow. For a real session choose **Operator report**, enter the controller model only and select **Create Session**. Choose an unused folder name. The rules document stays unchanged.
3. Select **Prepare A and B** and **Show A and B in Finder**. Give the operator just the two files. Try A first, then B on a compatible host. Do not listen to actuator data through a sound device.
4. After personally trying both alternatives on the specified controller, confirm this in the sheet. Choose A, B or **No preference**. **Skip** records no observation. Each answer is final and saved immediately. Use **Resume Session** to continue from a folder after closing the sheet.
5. After the last pair choose **Export Results**. The report gives settings in their own units. A setting is selected only in operator mode when decisive votes cover both presentation orders equally and one setting wins more votes. Equal votes, skipped trials that leave the orders unbalanced, or no decisive responses give no selection. Rehearsal never selects settings.

The model and confirmation are self-reported. These choices describe preferences on the stated setup. They establish neither device identity nor force delivered to a hand. Exporting results leaves the project unchanged.

## Apply a preference

Open the intended rules document and choose **Bake → Paired Calibration → Resume Session…**. Select the completed session folder containing `plan.json`, the pairs and their answers. Composer regenerates the trials and checks the saved answers. A detached `results.json` file alone cannot apply changes.

The sheet shows each current and proposed value side by side. Each choice starts unchecked. Select the changes you want and choose **Apply to Project**. Use **Edit → Undo** to revert the group. Only the numeric settings enter the rules. The model, votes, host details and session folder stay private. A subsequent save or Send to Game carries the edited settings like any other project change.

| Choice | When the setting is available |
| --- | --- |
| `materialForce` | Enable Material press and match the material ID, modulus, Poisson’s ratio, radius and travel, including any custom table. A hold threshold must leave the trial curve uncapped. |
| `yieldClick` | Use the matching press with Break selected and a reachable yield threshold. The detent changes in the baked yield clip. |
| `heartbeatCarrier` | Enable Continuous states and match the trial rate in beats per minute. |
| `pulseGap` | Use the same rate. The fraction scales with the period if you later edit BPM. |

A setting also needs balanced, decisive operator votes. A disabled row explains why it cannot change. A press mismatch leaves independent heartbeat choices available. A trial isolates a single parameter. Review the combined effect separately before relying on it. Adjusting the click keeps the trigger strength table and release timing intact.

With a completed operator session, inspect its JSON comparison first. This example applies just the two heartbeat preferences when both are available. Replace the example paths with your own.

```sh
cli=.build/release/haptic-composer
session=/path/to/finished-session
rules=/path/to/working.hapticrules
"$cli" calibrate review "$session" --rules "$rules"
"$cli" calibrate apply "$session" --rules "$rules" \
  --axes heartbeatCarrier,pulseGap --out build/Selected.hapticrules
```

The command requires a new filename. If any requested choice is unavailable, the entire edit fails. Existing project history is preserved with one additional operation, subject to the document's history budget. As with any new edit after undo, a pending redo branch is replaced in the new copy. A document with history disabled stays unenrolled.

## Try the controls offline

Recreate [Tuned.hapticrules](../Examples/Tuned.hapticrules) with hand-authored starting values and no recorded votes. This writes a 54 Hz primary pulse with a 0.18-beat gap (120 ms at 90 bpm), a hardwood press and a 0.52 detent level. The break occurs at 587 ms in the synthetic 1 kHz sweep and the off request follows at 588 ms.

```sh
cli=.build/release/haptic-composer
mkdir -p build
work=$(mktemp -d "$PWD/build/tuning.XXXXXXXX")
"$cli" states Examples/Press.hapticrules --carrier-hz 54 --gap-fraction 0.18 \
  --out "$work/Heartbeat.hapticrules"
"$cli" press "$work/Heartbeat.hapticrules" --yield-n 1400 --full-force-n 3300 \
  --click-level 0.52 --out "$work/Tuned.hapticrules"
cmp "$work/Tuned.hapticrules" Examples/Tuned.hapticrules
"$cli" press-sweep "$work/Tuned.hapticrules"
"$cli" bake --rules "$work/Tuned.hapticrules" --profiles --materials wood \
  --bpm 90 --breaths none --proximity none --yield clips --library "$work/Profiles"
```

The two sampled actuator clips are for a haptic host only. The static trigger file describes resistance. Older readers may ignore or discard the optional tuning fields on save.

## Command line

The following commands exercise a rehearsal and skip every question. Each output path must be unused.

```sh
cli=.build/release/haptic-composer
mkdir -p build
work=$(mktemp -d "$PWD/build/calibration-demo.XXXXXXXX")
session="$work/Practice"
"$cli" calibrate start Examples/Press.hapticrules --material wood --seed 73 --repetitions 2 --out "$session"
for trial in 1 2 3 4 5 6 7 8; do
    "$cli" calibrate pair "$session"
    "$cli" calibrate answer "$session" --trial "$trial" --choice skip
done
"$cli" calibrate status "$session"
"$cli" calibrate finish "$session" --out "$work/Results"
```

For a separate operator session, add `--operator --model "<controller model>"` to `calibrate start`. Use `calibrate status` to find the current trial and `calibrate pair` to prepare its folder. Use that number with `calibrate answer`. Only after trying both alternatives, supply `--choice A`, `--choice B` or `--choice tie` with `--felt-both`. A skip uses `--choice skip` alone. There is no automatic playback command. An answered trial cannot be submitted again.

## Answers from Haptic Preview

Haptic Preview, the iPhone companion in the Tactile repository, can act as the controller host. Give it the two files of the current `pair-NN` folder. It plays them as A and B at one gain and writes a small answer file for that trial. Record the file on the Mac:

```sh
"$cli" calibrate answer "$session" --from-file answer-03.json
```

In the app, choose **Record Answer from iPhone…** on the trial. Composer remains the only writer of the session folder. The answer file is read, checked and then stored through the same path as a typed answer.

- The file must name the current trial and carry the SHA-256 digest of the pair it was given for. Composer compares that with its own digest of the regenerated pair. A file for another trial, another pair or a changed pair is refused and nothing is saved.
- Both the incoming file and the saved answer with its session details must fit within 128 KiB. If either is too large, the trial stays open. Send a smaller answer for the same pair.
- A, B and no preference need the host's confirmation that both alternatives were tried. A skip takes none. In a rehearsal session the choice is stored as practice without a confirmation of its own, as for a typed answer.
- The host states its gain, its controller model and how faithful its playback is. The gain must stay the same for every tried pair of a session. These fields are self-reported and are stored under `host` in `answer-NN.json`.
- A trigger pair is **faithful**: the phone sets the same ten-zone effect. A sampled `.s8` pair is **approximate**: the phone can only follow the drive through Core Haptics. By default the phone skips those pairs. An approximate A, B or no-preference answer is accepted, counted under `approximate` for its comparison and left out of every vote, so it can never select a setting.

`results.json` gains a `hosted` list (trial, comparison, host, fidelity, gain and controller model) when a host answered any trial. Sessions answered only by hand produce the same files as before. No session has been answered on a controller yet, and none of this was tried on an iPhone here.

## What changes

The test isolates one parameter at a time. All constants below are uncalibrated design choices.

| Comparison | Alternatives | Host input |
|---|---|---|
| Material resistance | 0.75 or 1.5 times the terminal force of the selected material and indenter | Ten-zone schema 1 right-side `.tactiletrigger` effect |
| Yield click | 0.25 or 0.65 detent level at the same threshold crossing | 0.3 s of stereo `.s8`, including a 0.1 s lead-in |
| Heartbeat carrier | 42 or 58 Hz for the primary pulse, fixed 0.21 beat gap | 4 s of stereo `.s8` |
| Pulse gap | 0.16 or 0.28 of the current beat, fixed 48 Hz primary pulse | 4 s of stereo `.s8` |

The force comparison uses the project's press radius and depth increment, or their defaults. A larger force scale requests less resistance at the same depth. The test rejects indistinguishable quantised curves. The click isolates the detent returned by a simulated `HC_PRESS_CLICK` crossing at half the zone-nine force. It excludes fracture, adaptive-trigger switching and release timing.

Heartbeat trials use the project's BPM or 90, strength 0.6, state gain 0.7, secondary carrier 55 Hz and zero irregularity. A fraction of 0.21 at 90 BPM is 140 ms. The raw files are headerless left/right interleaved signed 8-bit drive values at 3,000 frames per second. Keep the two sides in order and route them only to haptic actuators. The portable runtime exposes `hc_fire_yield_click` and `hc_render_pulses` for hosts. The ordinary render functions retain their original defaults of 48 Hz and 0.21.

## Session and result format

Linear travel keeps `plan.json` schema 1. Custom travel uses schema 2 for the plan and result. It stores all ten metre depths in `depthTableM` and retains the average step in `depthPerZoneM`. A session folder contains the plan with the UTC start time, mode, optional self-reported model, session ID, seed, repetitions, material, indenter settings and BPM. Each shuffled block presents all four comparisons once. Each comparison independently shuffles equal numbers of low-first and high-first trials. Allowed repetitions are 2, 4, 6 or 8. The plan and answer files are local records. Keep them private while administering the comparison. Anyone inspecting the files or seed can infer the order.

Each `pair-NN` folder contains only `A` and `B` with the same extension. Each `answer-NN.json` records its UTC time, mode, index, choice, confirmation and hashes of the plan and pair. Reopening checks the plan digest, regenerates every pair and rejects changed files, missing trials and inconsistent confirmations. Checksums detect accidental changes and provide no identity or authenticity guarantee. Keep a session folder intact when moving it.

`results.json` records the mode, dates, model when supplied, context and per-axis vote counts. A chosen setting also writes its exact winning file alongside the report. Carrier and gap winners remain independent trials. They have not been evaluated together. Raw actuator clips and trigger effects are separate from the project. Rehearsal exports only a clearly marked report with no selected values or winning files.

Use `swift test -j 3 --filter calibration` for offline checks of order balance, candidate differences, signed drive timing, session resumption, changed files and rejection of unconfirmed responses. No controller or optional SDK is required.
