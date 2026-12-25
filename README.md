<img src="Resources/IconArtwork/Previews/Default-128.png" width="112" alt="">

# Haptic Composer

Design material-driven haptic responses and export patterns for Tactile.

**Developer preview** · macOS 27 on Apple silicon · Swift 6 · Apache-2.0

## Try the sample

Open `HapticComposer.xcodeproj` with Xcode 27 and run the app, or use `./script/build_and_run.sh`. Open [Sample.hapticrules](Examples/Sample.hapticrules) from the File menu. The sample uses generated data and runs locally.

Adjust a contact parameter and compare its waveform and spectrum before testing on a controller.

Import [StickSlip.json](Examples/StickSlip.json) to compare a regular slide with one that releases in bursts. The [offline replay check](docs/Engine.md#replay-a-slide-in-c99) compares every actuator sample with the C99 runtime. It needs no controller or Tactile installation.

Drag to orbit, use the zoom slider to inspect details, and double-click to reset the camera. Save the project to preserve the inputs. Export creates a separate runtime artifact.

## Paired calibration

Choose **Bake → Paired Calibration** to [prepare blinded A/B controller files](docs/Calibration.md) for material resistance, yield click, heartbeat carrier and pulse gap. Offline rehearsal is the default. The app and CLI can resume the same folder. An operator report requires a model and personal confirmation after trying both alternatives on a separate compatible host. The Haptic Preview iPhone companion can host the trials. Record its answer files with `calibrate answer --from-file` and its review bundles with `import-review`.

After a completed operator session, [review the proposed settings](docs/Calibration.md#apply-a-preference) and select individual values to apply as one undoable edit. The CLI equivalent is `calibrate review` followed by `calibrate apply`. Practice trials and approximate playback cannot select a setting. The calibration sheet never starts a controller.

For an offline example, open [Tuned.hapticrules](Examples/Tuned.hapticrules). In **Bench → Heartbeat**, adjust the primary carrier and pulse gap. In **Mechanisms**, adjust the yield click. Bake profiles with **Include yield clips** to compare the effects separately. These settings are hand-authored starting values.

## Inspect an iPhone trigger sweep

Choose **File → Review Trigger Sweeps…** and select a Haptic Preview `.hapticreview` bundle. The [travel table](docs/Press.md#review-recorded-travel) groups finger and arm positions at ten design points. It opens a local read-only view. **Import Device Review…** is the separate command that adds records to your benchmark history.

Use **Pull & release** to find offsets that disappear in the combined average. Open [Press.hapticrules](Examples/Press.hapticrules), choose **Bake → Compare Trigger Sweeps…** and select [Travel.hapticreview](Examples/Travel.hapticreview) for a [synthetic comparison](docs/Press.md#compare-pull-and-release). See how the saved design differs from your project's predicted strengths. An optional completed calibration session previews the effect of an eligible preference without changing any settings.

Try [the synthetic recording](Tests/KitTests/Fixtures/replay.hapticreview) in the app, or run the following from the mounted disk image. The review is read-only and needs no controller.

```sh
"Command Line/haptic-composer" inspect-review Tests/KitTests/Fixtures/replay.hapticreview --json
```

From a source checkout, use `swift run haptic-composer` in place of `"Command Line/haptic-composer"`.

## Continuous haptic states

Choose **Bake → Bake Profiles** for a [reproducible Tactile library](docs/Profiles.md) with one press curve per selected material and independent, finite heartbeat, breathing and proximity clips.

Open [States.hapticrules](Examples/States.hapticrules) and scrub the bench to inspect the mixed actuator stream. The [state guide](docs/States.md) describes how heartbeat, breathing and proximity interact with impacts and how to bake a sampled library. A physical controller is optional for development. No hardware calibration has been performed.

## Compose a contact sequence

Import [ContactBench.json](Examples/ContactBench.json) in Bench, then choose **Edit Contacts** (⌥⌘E). Drag a roll or slide to line it up with an impact. Change its materials, speed, pan or gain and check the frame count, queue depth and voice steals before applying the sequence as a single undoable edit. [The sequence guide](docs/Engine.md#edit-a-contact-sequence) covers tags, staggering simultaneous events and the offline JSON round trip.

If contacts overlap long enough to steal a voice, choose **Plan Starts**. Set the maximum acceptable delay and the callback size. Compare original and proposed onsets, see which contacts cross fixed state releases, then decide whether to use the draft. Try [a breaking tile](docs/Engine.md#tile-break-with-active-contacts) to prevent four interruptions with up to 8 ms of delay, or [a simultaneous burst](docs/Engine.md#simultaneous-contacts-and-state-releases) to see why a 500 ms allowance succeeds where 499 ms fails.

## Find timing problems

Open [States.hapticrules](Examples/States.hapticrules), import [ReleaseBurst.json](Examples/ReleaseBurst.json) in Bench and choose **Bake → Review Event Timing**. Change the callback size and select a bar to inspect a burst. Compare the modeled losses from queueing a whole block at once with the actual sample-by-sample result. **Copy Timing Report** gives you the same JSON as the [offline CLI and C99 check](docs/Engine.md#review-event-timing). No controller is needed.

## Material resistance preview

In Mechanisms, turn on **Material press** to inspect ten zones of contact force and resistance. Choose **Custom travel** for nonlinear depths and **Run offline sweep** to check the 1 kHz host response. The [press guide](docs/Press.md) covers the opt-in project upgrade, CLI report, static Tactile export and host-side break and hold behaviour. These settings have no hardware calibration yet.

To try a connected DualSense, choose **Test resistance…** and review the selected device before starting the [12-second R2 test](docs/Press.md#test-right-trigger-resistance). It uses Apple's Game Controller framework and needs no additional SDK. Tests use a simulated port. Physical feedback and release behaviour remain unverified.

To review a finished test offline, open [Press.hapticrules](Examples/Press.hapticrules), choose **Bake → Review Saved Trigger Test…** and select [Right-trigger.json](Examples/Right-trigger.json). Compare [recorded mode changes and predicted press events](docs/Press.md#review-a-saved-trigger-test) using the saved settings and the open project. The synthetic example needs no controller.

## Xcode

Open [HapticComposer.xcodeproj](HapticComposer.xcodeproj) directly. Select **My Mac** on Apple silicon. XcodeGen and a development team are unnecessary for local builds.

| Shared scheme | What to run |
| --- | --- |
| `HapticComposer` | ⌘R opens the editor. Choose File → Open Demo. ⌘U runs the kit tests. Product → Archive includes the CLI. |
| `HapticComposerCLI` | ⌘R runs `haptic-composer --help` in the debug console. Edit the Run arguments to try a command with an absolute sample path. |
| `HapticComposerTests` | ⌘U runs the Swift Testing suite without opening a document. |

The static library target `HapticComposerKit` contains the processing code used by all three schemes. It shares its sources with the Swift package. The checked-in project contains no machine-specific paths or signing team.

## Command line

```sh
swift build
cli="$(swift build --show-bin-path)/haptic-composer"
mkdir -p build
"$cli" inspect Examples/Sample.hapticrules
"$cli" preview Examples/Sample.hapticrules
"$cli" export Examples/Sample.hapticrules --out build/Example.tactilepattern
"$cli" --help
```

[Engine guide](docs/Engine.md) · [Runtime](Runtime) · [Architecture and roadmap](docs/Roadmap.md) · [Contributing](CONTRIBUTING.md) · [Packaging](docs/Release.md)

## Project history

After an edit, choose **Keep History** to save undo and redo with the `.hapticrules` file. Use **Project History** in the toolbar to inspect edits, change the storage limit or relink a moved asset. Change a material, a rule gain or the press setup. Send to Game omits saved history from the rules it publishes.

Open a writable copy of [History.hapticrules](Examples/History.hapticrules) to try it. Three edits are active. Choose **Edit → Redo** for “Enable the hardwood press response”, then undo to return to the saved state.

Choose a separate output for patterns, triggers, signed drives and trigger test reports. The editor and the CLI protect linked files from the current project and its undo and redo steps. This includes files inside linked folders, such as the recorded sweeps in a review bundle. The editor also checks unsaved links. You can replace an unrelated regular file, but use a new name for a symbolic link, hard link or library folder.

A project with history may contain deleted data. Use the [history commands](docs/STUDIO_PROJECT.md) to make a clean copy of the current content before sharing.

```sh
mkdir -p build
work=$(mktemp -d "$PWD/build/history-demo.XXXXXXXX")
swift build -c release --product haptic-composer
cli=.build/release/haptic-composer
"$cli" history init Examples/Sample.hapticrules --out "$work/Working.hapticrules"
"$cli" history verify "$work/Working.hapticrules"
"$cli" history extract "$work/Working.hapticrules" --out "$work/Current.hapticrules"
```

## Send to Game

Use **Send to Game** (⌥⌘L) to publish a snapshot into a local development channel. The [Studio Link guide](docs/STUDIOLINK.md) covers optional sending after save, file transfer and host acknowledgements. This tool supports `.hapticrules` documents, which can include the original events. Review embedded input data before sending a document. Sending never starts hardware playback.

To send an existing asset, substitute its path in `haptic-composer link send Examples/Sample.hapticrules --channel preview --id sample`. Use the returned sequence number with `haptic-composer link status --channel preview --seq 1`. Run `./script/check_link.sh` for an isolated sender and C99 receiver check. The inspection receiver deliberately rejects updates.

## Local benchmarks

Run `haptic-composer bench` to record a local measurement. The [benchmark guide](docs/Benchmarks.md) explains how to compare measurements, combine histories and interpret alerts.

The CPU gate renders the finite state mix with the original bench contacts. It records elapsed time, peak magnitude, stolen voice count, the exact actuator byte digest and mean absolute residual for the wood press. This run needs no SDK or controller and does not establish device feel.

## Verification

Run `swift test` for package checks. Run `./script/verify_xcode.sh` to test all three shared schemes and compare the standalone and embedded commands. On a Mac with a graphical login, `./script/test.sh` also builds the application, checks sample reproducibility and export, opens the sample in a dedicated instance and waits for a completed offscreen Metal frame and verified test process exit. Use a new output path for each export.

| Check | Evidence |
| --- | --- |
| Build | Swift package and Xcode application |
| Tests | [Test sources](Tests) and the local verification script |
| Device | The smoke check covers a Mac GPU frame. External hardware and host-game behaviour require separate testing. |
| Reference | See the [engine guide](docs/Engine.md) for methods, limits and reproducible checks. |

This is a source preview. Published binaries, when available, are distributed through GitHub Releases.

## License

[Apache License 2.0](LICENSE) · [NOTICE](NOTICE)
