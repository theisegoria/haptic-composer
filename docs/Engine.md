# Contact bench and runtime

Drop a metal ball on wood, let it roll, then change the surface to cork. The bench shows how the impact frequency, decay and actuator levels respond. Import [ContactBench.json](../Examples/ContactBench.json) in the app to try all five contact types. Scrub the timeline to inspect the left and right peak envelopes, a short-time spectrum or the ten dial zones.

The standard editor works offline and includes an explicit [R2 resistance test](Press.md#test-right-trigger-resistance) through Apple Game Controller. An [optional CTactile build](#optional-controller-playback) adds a separate action for physical testing. All material properties and response defaults are starting points. A successful render establishes file compatibility. Controller feel and end-to-end latency still need hardware testing.

Press Space for elapsed-time preview. Scrubbing pauses the cursor. The **Bake** menu can write an editable pattern, a sampled library folder, dial feedback or raw signed drive directly from the active document. The standard Play control always runs the visual preview, including in controller-enabled builds.

## Edit a contact sequence

In **Bench**, choose **Edit Contacts** (⌥⌘E). The sheet starts with the embedded event file, or six sample contacts if the project has no file. When Single contact is active, applying a sequence switches to Events and retains the previous single-contact settings.

1. Use **Add Contact** to start an impact, slide, roll, fracture or detent at the first frame after the selected contact. You can add several in succession while the render is updating. The editor uses the latest duration, including material and tag rules. If the next contact would run past 60 seconds, the editor keeps the sequence unchanged. **Duplicate** starts a copy at the same time. Move a row up or down to change the order of contacts that start on the same frame.
2. Drag a bar horizontally or select a row and type its zero-based **Start frame**. Use the arrows beside the field to move one frame at a time. At 3,000 Hz, three frames equal 1 ms. Frame edits keep the contact within 60 seconds using its current duration, even while the preview updates. **Start (s)** accepts times between frames. Re-entering the displayed frame keeps a valid fractional timestamp intact. A contact must last at least 5 ms.
3. Choose the two materials and adjust mass, gain, pan, drop height or speed. Blank numeric fields inherit their defaults. A tag can match a rule. Slides can also enable stick-slip. The inspector shows the result of the current edit after an offline render. Resolve any field error before applying or exporting.
4. Check peak queue depth, extra drains and voice steals. **Export Events** writes a new JSON file without changing the open project. **Apply Sequence** makes a single history entry, and **Cancel** discards the draft. Use **Bake → Review Event Timing** for the callback model and release checks.

To test the same workflow without a device, start with an example and an empty directory.

```sh
cli=.build/release/haptic-composer
work="$(mktemp -d)"
"$cli" events import Examples/Sample.hapticrules Examples/ContactBench.json --out "$work/Contacts.hapticrules"
"$cli" events export "$work/Contacts.hapticrules" --out "$work/Events.json"
cmp Examples/ContactBench.json "$work/Events.json"
"$cli" timing "$work/Contacts.hapticrules" --block-frames 128
```

The event commands validate the whole sequence with the project rules and require a new output path. Import and stagger activate Events and omit saved undo history and links by default. For a working copy, append `--keep-history` to either command. If the source keeps history, each change adds one undoable edit to the copy. A plain project stays plain.

History can include deleted events and private inputs. Before sharing a working copy, use [history extract](STUDIO_PROJECT.md) and review the embedded events. Asset links stay relative to the project folder, so a copy saved elsewhere may need relinking.

Export reads the embedded sequence even while Single contact is active. An unchanged input retains its original bytes. Edits preserve material definitions, bus gains and extra JSON fields on the event file and its rows. A duplicate inherits the original row’s extra fields. Formatting can change on edited files. The supported range is 1 to 4,096 contacts.

### Separate simultaneous starts

The badge on the selected bar counts contacts in that lane starting on the same 3,000 Hz frame. **Same start frame** includes every lane. Select an indexed row in the list, then choose **Stagger Contacts** to change the timing of this group. The first contact stays put. Each remaining contact takes the next free start frame in list order, skipping other groups and retaining its duration. A contact that would extend past 60 seconds cancels the whole edit.

The CLI uses the same zero-based list index. Try the 32 silent detents that coincide with three state releases.

```sh
cli=.build/release/haptic-composer
work="$(mktemp -d)"
"$cli" events import Examples/States.hapticrules Examples/ReleaseBurst.json --out "$work/Burst.hapticrules"
"$cli" events stagger "$work/Burst.hapticrules" --event 0 --out "$work/Spread.hapticrules"
"$cli" timing "$work/Spread.hapticrules" --block-frames 32
```

On this example the last detent moves 31 frames, about 10.3 ms. The exact queue peak drops from 32 to 4 and the extra drain disappears. The contacts still overlap long enough to steal 16 voices. Check both counters and the new timing before applying the edit.

### Plan starts with a delay limit

Open **Edit Contacts → Plan Starts** to see whether a sequence can keep every contact active for its full duration. Choose a maximum delay in whole milliseconds and the host callback size in frames. At 3,000 Hz, 1 ms permits three frames of delay. The preview compares onsets on this frame grid. **Set Required Limit** changes only the preview. **Use Plan** updates the draft. Choose **Apply Sequence** in the editor to make one undoable project edit.

The planner uses the same callback render for its timing report and waveform comparison, and checks it against a separate single-frame render. Changing only the delay limit reuses the last comparison for this draft and callback size. If the previous limit blocked a proposal, the first limit that permits it triggers a fresh check before **Use Plan** becomes available. The command line saves the exact project it verified.

The planner reserves callback space for fixed state changes and finds the earliest usable start for each contact in playback order. Every voice stays occupied for the exact frame count used by the C runtime, including muted contacts. A contact can move later to wait for a free voice, avoid a full callback or preserve the order of source rows that would otherwise tie. Existing same-frame order and the JSON list order remain intact. The proposal retains contact types, gains, panning, durations, tags and material fields. The mixed signal, ducking and total render length can change.

Startup state changes stay before contacts on frame zero. Fixed state releases stay after contacts on their release frame. When a contact would move from before a release to after it, the plan identifies the source index and the crossed frame. The exact timeline and the preloaded callback model share a 32-entry queue. The timeline also has 16 contact voices. The planner checks the proposed timeline against single-frame rendering, refuses any remaining voice steals, extra drains or preloaded queue rejections and reports early updates separately. A host that preloads an entire callback can still fire contacts early. Use the exact timeline for frame-accurate delivery.

#### Tile break with active contacts

Import [TileBreak.json](../Examples/TileBreak.json) into the sample project. A ceramic tile cracks against stone and fourteen fragments hit the floor. Each of the twenty contacts starts on a different frame. The queue peaks at just one command, yet the four slides and rolls arrive while all sixteen voices are busy.

```sh
cli=.build/release/haptic-composer
work="$(mktemp -d)"
"$cli" events import Examples/Sample.hapticrules Examples/TileBreak.json --out "$work/Tile.hapticrules"
"$cli" events plan "$work/Tile.hapticrules" --max-delay-ms 7
"$cli" events plan "$work/Tile.hapticrules" --max-delay-ms 8 --out "$work/Shifted.hapticrules" --json
"$cli" timing "$work/Shifted.hapticrules" --block-frames 32
```

The 7 ms limit blocks the plan. At 8 ms the final four contacts move from frames 396, 399, 405 and 411 to 420, 423, 426 and 429. The delays are 8, 8, 7 and 6 ms. The first sixteen contacts keep their starts. Voice steals fall from four to zero. Compare the scope and drive values before accepting the new mix. The first difference occurs at frame 396.

#### Simultaneous contacts and state releases

Try the original burst before staggering it. The first plan is a read-only report. The second writes a new project only if the budget and the 60-second limit both hold.

```sh
cli=.build/release/haptic-composer
work="$(mktemp -d)"
"$cli" events import Examples/States.hapticrules Examples/ReleaseBurst.json --out "$work/Burst.hapticrules"
"$cli" events plan "$work/Burst.hapticrules" --max-delay-ms 499 --json
"$cli" events plan "$work/Burst.hapticrules" --max-delay-ms 500 --block-frames 32 --out "$work/Planned.hapticrules"
"$cli" events export "$work/Planned.hapticrules" --out "$work/Planned.json"
"$cli" timing "$work/Planned.hapticrules" --block-frames 32
```

At 499 ms the read-only report returns `delayLimit` with the first blocked row at index 16. At 500 ms the first 16 detents start on frame 11,985 and the other 16 move to frame 13,485. All three releases stay on frame 11,985. The shifted contacts pass those releases. The table compares the same callback size before and after accepting that delay.

| Offline check | Original | Proposed |
| --- | ---: | ---: |
| Longest shift | 0 | 1,500 frames · 500 ms |
| Total frames | 13,485 | 14,985 |
| Peak queue depth | 32 | 19 |
| Extra drains | 1 | 0 |
| Voice steals | 16 | 0 |
| Rejected preloaded updates | 3 | 0 |
| Early preloaded updates | 32 | 35 |

The comparison aligns both renders by frame and treats shorter tails as silence. **Scope frames changed** counts frames where either channel differs before quantization. **Drive values changed** counts individual signed actuator values. **Largest step** is the maximum absolute difference in those values. The example’s floating-point scope matched throughout. Moving a contact changes when the runtime consumes random numbers for the contact seed. Dither during the fixed release changed six signed values by one step each on the development Mac. The planned output stayed silent from frame 12,000 onward.

If you already used **Stagger Contacts**, the second group now needs a shift of 1,484 frames, about 494.667 ms. A 495 ms budget covers it. The first 16 starts stay fixed. The next 16 move from frames 12,001–12,016 to 13,485–13,500, clearing the remaining 16 voice steals without crossing any additional releases.

The read-only report also distinguishes `ready`, `unchanged` and `timelineLimit`. Supplying `--out` for a blocked plan fails without writing. Existing destinations are protected. An unchanged copy preserves the source bytes. In a history-enabled project, the revised copy records **Plan Contact Starts** as a single undoable edit within the project’s history budget. If the bench is in single-contact mode, switch to Events or import a sequence first. This is an offline timing check. Hardware response and end-to-end controller latency require separate testing.

The [C99 host](../Examples/replay_timing.c) independently schedules the first and second groups around the fixed releases. To compare the two signed actuator drives at six callback sizes, continue in the same shell.

```sh
"$cli" render "$work/Burst.hapticrules" --out "$work/Burst.s8"
"$cli" render "$work/Planned.hapticrules" --out "$work/Planned.s8"
cc -std=c99 -O2 -IRuntime Examples/replay_timing.c Runtime/hc.c -lm -o "$work/check-timing"
"$work/check-timing" "$work/Burst.s8" "$work/Planned.s8"
```

## Material resistance

The [material press preview](Press.md) adds an optional ten-zone contact curve, yield simulation and a portable C event state machine. The original dial remains the default.

## Edit the bench

**Materials** edits mechanical properties and previews nominal frequency and decay. Import Presets accepts a JSON array of material records containing `id`, `name`, `stiffness`, `loss`, `density` in kg/m³, `grainMM`, `modulusGPa`, `poisson` and `restitution`. Event-file material definitions take precedence for imported sequences.

In **Rules**, **Material B** includes identifiers defined only by the event file. Import `Examples/ContactBench.json`, add an impact rule for `cork` and set Gain to zero. The impact at 0.20 seconds falls silent while the opening wood impact plays. Switching to a file without cork keeps the condition visible as **Unavailable**. Choose **Any** to remove the material condition.

**Rules** applies the first matching recipe. Rules with a matching second material precede catch-all rules. A rule can also carry a **Tag** condition. It then applies only to events with exactly that tag, and it precedes untagged rules. The order is tag and material, tag only, material only, then catch-all. Rules of equal rank keep their saved order. Tags are case-sensitive and hold 1 to 64 characters without surrounding spaces. Clear the field to match any event. In single-contact mode, **Event tag** in the Bench inspector labels the test contact. A project with a rule tag or an event tag is saved as version 2. Earlier readers reject it, since they would otherwise apply a tagged recipe to every event. A rule scales gain, carrier and damping. The current route supports events only. Marathon Spatial audio rendering is unavailable.

**Bench** initially shows the project sequence. Editing a contact card switches to a single impact or slide. Turn off Single contact to return to the complete sequence. A single impact uses a sphere radius inferred from mass and density, the lower restitution coefficient of the two materials and a fixed second body. The impulse is `(1 + e)mv`. Contact time uses the two-body Hertz effective modulus. In slide mode, force multiplied by speed and a 0.2-second reference interval controls response. The waveform compares a limiter tap against the final signed samples. The shaded band is a provisional 50–400 Hz target.

**Actuator** chooses the channel for both graphs. **Auto** follows the larger absolute peak of the mixed waveform in the visible interval. Equal peaks select the left side. The waveform icon marks the displayed side beside its peak level. Choose **Left** or **Right** to follow one actuator across overlapping or muted contacts. Both waveforms use the same peak scale. This changes the display only. Exports and controller playback keep both channels.

**Mechanisms** edits ten continuous zone strengths. Drag the curve or type values. The residual row shows how far each requested value moves when rounded to a valid integer. Compile exports this profile as a Tactile dial.

## Build a pattern library

Run these commands from the project root with Xcode 27 selected.

```sh
swift build
cli="$(swift build --show-bin-path)/haptic-composer"
mkdir -p build
"$cli" demo --out build/Impact.hapticrules
"$cli" export build/Impact.hapticrules --out build/Impact.tactilepattern
"$cli" render build/Impact.hapticrules --out build/Impact.s8
"$cli" trigger build/Impact.hapticrules --out build/Dial.tactiletrigger
"$cli" export Examples/States.hapticrules --out build/States.s8
"$cli" export Examples/States.hapticrules --out build/States.tactilelibrary
"$cli" bake --rules build/Impact.hapticrules --events Examples/ContactBench.json --library build/Contacts
```

`export` uses the filename extension to select the same output as the Mac editor. Use `.tactilepattern` for editable contacts, `.tactiletrigger` for trigger feedback, `.s8` for the exact mixed drive, or `.tactilelibrary` for a sampled library of the current bench. For continuous states, use the drive or sampled library to preserve the mix.

`demo` requires a new `.hapticrules` file. Use a separate output path for `export`, `render` and `trigger`. These commands can replace previous output files and reject aliases of their project and event inputs. `render` requires `.s8` and `trigger` requires `.tactiletrigger`.

Direct exports in the editor reuse the bench preview when it matches the complete project. A changed contact, material, gain or state mix requires a fresh render. Choose **Cancel** in the status bar to stop a direct export. Editing the project or closing the editor also requests cancellation. Cancellation before the final write keeps the previous file intact. A write that has already committed stays on disk.

**Bake Library** treats the rule and event selections independently. With **Current bench**, the library contains the selected single contact or complete sequence, even if the document still holds an imported sequence. Selecting another rules document applies its recipes, matching material presets, mix and dial to the current events. The current mass, drop height and contact settings are retained. Explicitly selecting an events folder instead replaces the bench with those sequences.

The library destination must be new. The baker stages the complete folder before publishing it. Supply a directory of event JSON files to bake a batch. It reads visible JSON files at that level in filename order. The event files replace the project's embedded bench for that bake.

The sheet locks the chosen rules, events and destination during a bake. Choose **Cancel** or press Escape to stop a batch. Cancellation before publication discards the staged files, so you can retry with the same destination.

| Command | Consumer | What it contains |
| --- | --- | --- |
| `export` to `.tactilepattern` | Tactile pattern editor | Standalone schema 1 pattern with timed effects per actuator. Impacts use clicks, detents use detents and sliding, rolling and fracture contacts use textures. Tactile chooses the final envelopes. |
| `render` | A game or a test harness | Exact bench output as raw interleaved signed 8-bit left/right drive at 3,000 frames/s. No header or padding. |
| `bake` | Tactile library browser | An `index.json`, a ten-zone dial document and one pattern per input with its sampled actuator clip. Keep each relative `.wav` alongside its pattern. Tactile uses its audio event container to carry the two actuator channels. Each 8-bit value occupies the high byte of a little-endian 16-bit sample. |
| `trigger` | Tactile trigger editor | A schema 1 `multiplePositionFeedback` effect named `dial`. The response peaks at positions 3 and 7. |

For the actual mixed envelopes and limiter response use `bake` or `render`. The compact editable pattern approximates the response with Tactile's parametric effects.

## Event data

A `.hapticrules` project saves numeric controls in `values` and stores any imported event JSON as Base64 in `input`. With no import, the project uses a procedural six-contact bench. The [event schema](events.schema.json) describes standalone input. The engine additionally checks material names, event durations and the 60-second timeline.

```json
{
  "schemaVersion": 1,
  "busGains": { "impact": 0.8 },
  "events": [
    { "kind": "impact", "time": 0, "materialA": "steel", "materialB": "wood", "massKg": 0.5, "dropM": 0.8 },
    { "kind": "roll", "time": 0.15, "speedMps": 0.4, "duration": 0.35, "pan": 0.6 }
  ]
}
```

- Each event requires `kind` and `time` in seconds. Valid kinds are `impact`, `slide`, `roll`, `fracture` and `detent`. Entries are sorted by sample time. Input order breaks ties.
- Stock materials are `steel`, `wood`, `stone`, `rubber` and `ceramic`. Define or override them in `materials` with normalized `stiffness` and `loss` and surface spacing `grainMM`. The default pair is steel and wood.
- An optional `tag` string labels an event for [rule conditions](#edit-the-bench), for example `"tag": "boss"`. An untagged event never matches a tagged rule. Event files with tags remain schema 1.
- Event mass and drop height override the project values. The default surface speed is 0.55 m/s. Event pan adds to project pan and saturates at −1 and +1. Per-contact `gain` and per-kind `busGains` default to unity.
- The bench accepts up to 4,096 events. Every contact must last at least 5 ms and finish by 60 seconds in both the source and the 180,000-frame render. The renderer rounds start and duration independently. If both round up and push the last contact past the end, move it one frame earlier. Dragging to the right edge finds the last legal start.
- The project carries its input with it, so reopening never depends on a sibling checkout.

## Response model

Choose **Slide → Stick-slip** on the bench or add `"stickSlip": true` to a `slide` event. The option models a brief release every four surface grains, with at least 20 samples between releases. Grain spacing and slide speed govern the spacing of the bursts. This is a tactile approximation. Existing slide rules, gain, pan and zero-speed silence still apply. A native host can send `HC_STICK_SLIP` as the contact kind and adjust its gain on `HC_SLIDE`. The sampled library and signed drive preserve the bursts. An editable Tactile texture retains the slide parameters only.

### Replay a slide in C99

Use `render --events` to render one event file with a project's material and mixing rules. The event sequence replaces the current bench for that render only, even if **Single contact** is enabled. Use `bake` for a folder of inputs. The [fixture](../Examples/StickSlip.json) starts with an ordinary 400 ms slide, waits 100 ms and repeats the same contact with stick-slip enabled. Both use a 0.4 m/s speed with 2 mm grain spacing.

~~~sh
cli=.build/release/haptic-composer
work=$(mktemp -d)
"$cli" render Examples/Sample.hapticrules --events Examples/StickSlip.json --out "$work/StickSlip.s8"
"$cli" bake --rules Examples/Sample.hapticrules --events Examples/StickSlip.json --library "$work/Slides"
cc -std=c99 -O2 -IRuntime Examples/replay_slide.c Runtime/hc.c -lm -o "$work/replay"
"$work/replay" "$work/StickSlip.s8"
~~~

The [standalone checker](../Examples/replay_slide.c) reconstructs the two contacts with the sample rules and tests callback blocks of 1, 31, 32 and 127 frames. It reports the first mismatched frame and channel. On the development Mac the Release CLI, Xcode command and embedded app command returned identical 2,700-frame stereo drives. Every signed byte also matched the high byte of the corresponding library sample. This checks the sample and the host's callback timing. It does not measure physical controller response.

When a field is invalid, the reported index is zero-based in the original file, before sorting by contact time. For example, `Broken: Missing or invalid field events[1].stickSlip.` points to the second event in `Broken.json`. The flag accepts a JSON Boolean. Only a slide may set it to true. A rejected input leaves the destination drive intact and publishes no partial library.

The contact frequency in Hz is `175 × sqrt(k × stiffnessScale / massKg)`, clamped to 35–450 Hz. Here `k` is the harmonic mean of both material stiffnesses. Drop velocity comes from `sqrt(2gh)`. Surface contacts substitute four times the tangential speed for the impulse estimate. The model compresses the resulting impulse `j` with `(j / (1 + j))^gamma`. These are perceptual mappings, with no claim of calibrated physical units at the actuator.

The impact voice combines the carrier with a half-frequency component at 40% amplitude and an exponential decay. The surface voices drive a damped resonator with stochastic or periodic contacts. Fracture uses a decaying stochastic contact rate. Equal-power pan feeds two soft limiters with deterministic triangular dither. Silent input produces exact digital silence. The spectrum view uses up to 384 samples, a Hann window and bins through 500 Hz.

## Embed the director

Compile [hc.c](../Runtime/hc.c) as C99 and link the math library where required. [hc.h](../Runtime/hc.h) also works from C++. The host owns all memory. Keep one director per stream and advance it on one thread.

```c
#include "hc.h"

void render_contact(int8_t drive[HC_REPORT_FRAMES * 2]) {
    hc_director d;
    hc_init(&d, 789);
    hc_gain(&d, HC_IMPACT, 0.9f);
    hc_fire(&d, HC_IMPACT, 180, 0.035f, 0.7f, -0.2f, 0.18f, 60);
    hc_render(&d, drive, HC_REPORT_FRAMES);
}
```

Retain the director between callbacks in a running game. To keep contacts in order with [state updates](States.md#runtime), post them with `hc_director_post_contact` and let the next render call admit them. Fire a voice at its exact sample offset by splitting the block there. `hc_fire` returns 0 for an invalid recipe, 1 for an available voice or 2 when an active voice is replaced. The director replaces the lowest score first, using contact level × current bus gain × fraction of frames remaining. This lets a muted slide or stick-slip voice give up its slot before a quieter impact that still contributes to the drive. Muted contacts still enter the timeline and count toward the 16-voice limit. Sixteen voices share five gain buses. A full report spans 32 frames or 10.67 ms. The 64-frame stream prefill belongs to the Tactile device path. The director performs no HID operations or memory allocation.

Run `swift test` for timing, pan, muting, overload, deterministic block boundaries, file layout and short previews. Validate output with Tactile's `tactile_pattern_load_file`, `tactile_pattern_render` and `tactile_trigger_from_document_file` before hardware review.

## Review event timing

Use **Bake → Review Event Timing** for the current bench. Choose a callback size, click the chart or step through nonempty blocks with the arrows. The first selection is the earliest busiest block. Orange bars exceed the 32-entry queue. The panel compares two dispatch strategies at 3,000 frames/s.

* **Preloaded callback** models a host that submits every update in a block before rendering the first frame. The first 32 fit. Later entries in that block count as rejections. Only admitted updates scheduled after the start of the block count as early. This is a simulation of a possible integration mistake.
* **Exact timeline** splits the block at every event frame. When another event arrives at the same frame and the queue is full, the director drains the queue without advancing time. The report compares the signed drive and pre-dither scope against a second render using one frame per call. Voice steals count replacement of an active contact when all 16 slots are occupied. A steal still delivers the new event.

To reproduce the release boundary, start with [States.hapticrules](../Examples/States.hapticrules) and [32 silent detents](../Examples/ReleaseBurst.json). They coincide with three state releases 5 ms before the four-second stop. At 32 frames per callback the preloaded model rejects all three releases and starts the contacts 17 frames early. The exact timeline delivers all 38 updates, drains once within a frame and keeps every actuator value zero from frame 12,000 onward.

~~~sh
cli=.build/release/haptic-composer
work=$(mktemp -d)
"$cli" timing Examples/States.hapticrules --events Examples/ReleaseBurst.json --block-frames 32
"$cli" timing Examples/States.hapticrules --events Examples/ReleaseBurst.json --json > "$work/timing.json"
"$cli" render Examples/States.hapticrules --events Examples/ReleaseBurst.json --out "$work/burst.s8"
cc -std=c99 -O2 -IRuntime Examples/replay_timing.c Runtime/hc.c -lm -o "$work/replay"
"$work/replay" "$work/burst.s8"
~~~

`timing` accepts 1–4,096 frames per callback and defaults to 32. Omit `--events` to use the project's current input. JSON includes only nonempty blocks in `preloadedBlocks`, zero-based frame numbers, exact queue statistics and the SHA-256 of the signed drive. No input path or contact labels are included. The command still succeeds when the model predicts a rejection.

For scheduled playback in a game, prepare a sorted array of `hc_timed_event` entries and call `hc_timeline_init` once. Keep that array alive and unchanged. Each entry needs a frame below the clip length and a valid state or contact. The bench orders startup, contacts in source order and releases on equal frames. Keep one initialized director and empty FIFO for the timeline. Call `hc_timeline_render` for each block with no more than `line.totalFrames - line.cursor` frames. A return value of 0 means the request failed. The scheduler needs no locks, allocations or additional output buffer. For live input with unknown future times, continue to use the direct posting API and check every return value.

The [independent C host](../Examples/replay_timing.c) also runs without a drive file. It compares 60 seconds of direct one-frame firing against scheduled playback at 1, 31, 32, 127, 480 and 4,096 frames per call. The 4,102 updates include 65 extra drains and 3,072 steals. All 180,000 stereo frames and both scope channels matched on the development Mac. These checks cover event delivery and timing in memory. They do not measure device latency, callback deadlines or transport recovery.

## Optional controller playback

The standard build has no controller dependency. To build the experimental controller variant, supply the macOS framework directory from a [Tactile](https://github.com/theisegoria/tactile) XCFramework with ABI 0.5. The build script copies that framework into an isolated, ignored build directory and enables `HC_ENABLE_CTACTILE` for the app. No SDK files are stored in this repository.

```sh
./script/build_with_tactile.sh "/path/to/CTactile.xcframework/macos-arm64_x86_64"
```

The script prints the path of an unsigned Debug build. It never opens the app. Apply your local signing configuration to the embedded framework and app before testing on a Mac that requires signing. The ordinary project and release builds remain offline.

1. Connect a DualSense or DualSense Edge over Bluetooth. Open a project in the controller-enabled build. The inspector initially shows a ready state. Playback is experimental and has not been verified on a physical controller.
2. Press **Play on DualSense** for one pass through the complete bench. This separate button checks CTactile's ABI and requests Input Monitoring if the SDK reports an undetermined status. If permission changes, reopen the app. Discovery uses shared access and selects the first connected, supported Bluetooth controller. USB audio, controller speakers and adaptive-trigger playback are outside this path.
3. Press **Stop DualSense** to cancel. Editing the project, closing the inspector or leaving the document also cancels its stream. A single window at a time owns output. The panel reports completion, dropped packets and underrun counts, or the reason playback failed.

The app checks the reported vendor, model, product, transport and HID haptic capability before starting the pump. A single producer feeds interleaved floating-point samples at 3,000 stereo frames/s. It validates the reported period against 32 frames per report, waits when more than 40 ms are queued and pads the last block with silence for the resampler. The first write may yield fewer output frames while the filter fills. Subsequent short writes, an invalid stream period, device loss or a drain timeout end the pass. On exit the app stops haptics, releases its retained handle and destroys the context. Driver counters describe software delivery only.

The test suite exercises the queue with an in-memory sink, including filter startup, backpressure, final silence, timing rejection and stopped output. Use the SDK check below to verify file interoperability separately.

## Optional Tactile integration check

With a local macOS CTactile SDK, run [test_tactile.sh](../script/test_tactile.sh) and pass the directory containing its framework.

```sh
./script/test_tactile.sh "/path/to/CTactile.xcframework/macos-arm64_x86_64"
```

The standalone C adapter loads the editable pattern and the sampled clip through the SDK. It requires finite, nonzero output on both actuators and verifies the named right-side dial. The check preserves its generated files in the ignored build folder. It never connects to a controller. Normal builds have no SDK dependency.
