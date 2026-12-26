# Bake a profile library

Use **Bake → Bake Profiles** to export one static trigger per selected material and separate, finite state clips. The batch uses the current rules document. It never connects to a device.

## In the editor

1. Open [States.hapticrules](../Examples/States.hapticrules) or your own project. Use **Mechanisms → Material press** to set the indenter and calibration. Use **Bench → Continuous states** to set strengths, jitter, bearing and state bus gain. Disabled sections use the defaults.
2. Choose **Bake → Bake Profiles**. Check the materials to include. Enter whole numbers separated by commas in the three state fields. Clear a field to leave that voice out.
3. Turn on **Include yield clips** to add a fracture and click clip for each selected material whose press breaks. The option starts off.
4. Set a fixed duration, check the trigger and pattern counts, then choose **Choose Destination** and supply a new library folder.

The sheet works from a copy of the project. **Cancel** or Escape dismisses it. During a bake, cancellation is checked between profiles and before the final move. Unfinished files stay in a temporary sibling folder that is removed on cancellation or failure. A completed library is left intact. Existing destination folders are never replaced.

For a combined sequence with contacts and ducking, continue to use **Bake Library** or **Sampled Library**. The profile batch has no impacts, contact voices or state-bus ducking.

## Command line

Run from the project root. Each output needs an unused directory name.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/haptic-composer"
mkdir -p build
"$cli" bake --rules Examples/States.hapticrules --profiles \
  --library build/Profiles.tactilelibrary
"$cli" bake --rules Examples/Press.hapticrules --profiles \
  --materials rubber,wood,steel --bpm none --breaths none --proximity none \
  --library build/PressOnly.tactilelibrary
"$cli" bake --rules Examples/States.hapticrules --profiles \
  --materials none --bpm 60,90,140 --breaths 12,20 --proximity 25,75 \
  --seconds 5 --library build/StatesOnly.tactilelibrary
"$cli" press Examples/Press.hapticrules --yield-n 450 --on-yield break \
  --out build/Yield.hapticrules
"$cli" bake --rules build/Yield.hapticrules --profiles \
  --bpm none --breaths none --proximity none --yield clips \
  --library build/Yield.tactilelibrary
```

The sample press has no yield force, so the last pair first saves a copy that breaks at 450 N.

Use `--profiles` in place of `--events`. Supply each option at most once. Each selected value creates one entry. A rate list never multiplies the number of press entries or other state clips.

| Option | Default | Accepted values |
| --- | --- | --- |
| `--materials` | All current materials | Comma-separated material IDs, or `none` |
| `--bpm` | 60, 90, 140 | 30…220 beats per minute |
| `--breaths` | 12, 18, 30 | 4…60 breaths per minute |
| `--proximity` | 25, 50, 100 | 0…100 percent closeness |
| `--seconds` | Current state duration, otherwise 4 | 0.1…60 seconds, rounded to the nearest 3 kHz frame |
| `--yield` | `none` | `clips` adds one yield clip per breaking material, `none` writes static triggers only |

Use `none` for any unwanted rate group. Each list requires distinct integers. Choose at least one material or state. Material IDs containing commas, leading or trailing whitespace or the reserved word `none` can be selected in the app or Swift API.

Enter `0,25,50,75,100` to export every point of a [custom proximity curve](States.md#proximity-curves). The `proximity-000.wav` clip uses the first point’s pulse rate and strength. The fixed mapping produces silence at 0%.

## Tactile library contents

The sample writes 24 files. The schema 1 `tactile.library` index points to five trigger documents and nine pattern documents. Each pattern has one adjacent actuator clip with a relative path. Copy the folder as a unit. All exported names, entry order and sample seeds are deterministic. Material IDs are sorted and numbered. State values are sorted numerically within each group.

- **Press** entries use the material ID in the index tags and the material name in the title. Each `press-NNNN.tactiletrigger` contains a right-side `press` effect with ten `multiplePositionFeedback` strengths. The [press settings](Press.md) determine radius, travel and calibration. A hold threshold caps resistance. Trigger switching at fracture and release still requires host updates. No force has been physically calibrated.
- **Yield** entries are optional. With `--yield clips`, each selected material whose press uses `break` and reaches its yield force also gets `yield-NNNN.tactilepattern` and an adjacent clip, numbered like its trigger. The clip is the director's drive over the [offline sweep](Press.md#nonlinear-travel): one second of travel, 100 ms held, one second of release and 100 ms at rest, 6,603 frames in all. It is silent until the yield instant, then carries the fracture and the click. The index summary gives the fracture time and the time of the trigger-off request in milliseconds. A material that never reaches the yield force, a `hold` press and a press without a yield force get no clip. Play the clip when the host detects the break at its own trigger position. The host still switches the trigger effect off and rearms on release. Without the option, a request writes the same files as before.
- **State** entries use names such as `heartbeat-090.tactilepattern`, `breathing-018.tactilepattern` and `proximity-050.tactilepattern`. Each selects exactly one [state voice](States.md) at its specified rate or closeness. The native director starts at seed 789. Current irregularity, strength, depth, bearing, master gain and bus gain still apply where relevant. Zero gain can produce silent output.
- **Finite duration** is explicit in every pattern's trim and index summary. The documented schema 1 clip event has no repeat field. It uses the Tactile `audio` event type to carry stereo actuator data in a 3 kHz PCM16 WAV container. The upper byte holds the signed drive code. The final 15 frames release the state. No soundtrack or playback command is included.

In Swift, create `var batch = ProfileBatch(project)`, change its material IDs, integer arrays or `seconds`, then call `try Engine.bakeProfiles(batch, from: project, to: destination)`.

## Offline verification

The [profile tests](../Tests/KitTests/ProfileTests.swift) check every index path, trigger strength table and pattern clip, direct C director parity at 30, 60, 90, 140 and 220 BPM, breathing variation, proximity gain, invalid requests, cancellation and exact repeatability. A yield test bakes five materials at 450 N. Four break and one never reaches the force. It compares each clip with the sweep's drive, checks silence before the fracture frame and repeats the bake with the material list reversed. The native Xcode and SwiftPM CLIs produced identical bytes for all 24 default files, including when the request lists were reversed.

The optional CTactile SDK loaded all nine default patterns, rendered 12,000 frames per pattern and decoded all five material trigger effects. This checks file compatibility only. No physical controller was connected or driven. The standard editor and CLI require no SDK.

The [tuning example](Calibration.md#try-the-controls-offline) exports six files with one material, one heartbeat and yield enabled. Repeated bakes matched byte for byte. The offline SDK check also decoded its press and rendered both stereo clips, with 12,000 heartbeat frames and 6,603 yield frames. The same shape applies to all requested heartbeat rates, and the same click level applies to all selected materials that break. A preference tested on one material or rate still needs evaluation on the others.
