# Local benchmarks

The CPU gate renders the finite state mix with the original bench contacts. It records elapsed time, peak magnitude, stolen voice count, the exact actuator byte digest and mean absolute residual for the wood press. This run needs no SDK or controller and does not establish device feel.

Run a Release build on the same Mac as previous runs. Each command appends to `.bench/history.jsonl` in the working directory. This directory is ignored by Git. Choose an empty destination directory name for the report.

```sh
swift build -c release --product haptic-composer
cli="$(swift build -c release --show-bin-path)/haptic-composer"
"$cli" bench --gate cpu
mkdir -p build
"$cli" bench report .bench/history.jsonl --out build/benchmark-board
```

Open `index.html` or `index.md` in the result directory. Both work offline. The HTML trend covers at most the last 30 values in each group. To combine tools, supply multiple JSONL paths or project directories after `bench report`. Use `--out other.jsonl` on a measurement to choose another history. Existing histories are validated before appending. Avoid putting personal or unrelated data in a history file.

## Confirm a timing alert

Keep the original report and history. From the same clean revision, machine, build and gate, record four fresh runs in a **separate** file. Use a new folder for each investigation. This CPU example uses the executable selected above.

~~~sh
mkdir -p build
check=$(mktemp -d "$PWD/build/repeat.XXXXXXXX")
for trial in 1 2 3 4; do
  "$cli" bench --gate cpu --out "$check/repeats.jsonl" || break
done
"$cli" bench report .bench/history.jsonl --confirm-with "$check/repeats.jsonl" --out "$check/board" --fail-on-confirmed
~~~

The original alert still requires a change strictly worse than three noise units. To confirm it, all four fresh values must be worse by more than two units against the **same** five original clean samples. Repeated values never enter that baseline. `--fail-on-confirmed` also fails on incomplete evidence and immediate hash or acceptance-limit failures. `--fail-on-regression` keeps the original alert gate. Choose just one exit policy. A missing or stale repeat file cannot confirm a result.

The extra column reports each repeat. Independent noise can cancel an isolated spike. Repeating the same interference can confirm a false signal, and genuine changes can fail to reproduce. Keep the original alert visible when investigating.

## Interpreting the report

- Each row is scoped by the originating tool, local installation, hardware, OS, build configuration, gate, seed, metric, unit and direction. Seed zero denotes a deterministic fixture without a dedicated random seed. Histories never require a network connection.
- A random installation ID in `~/Library/Application Support/StudioBench/installation.txt` distinguishes similar Macs on the same configuration. The tools read no hardware serial number. Records contain the chip name, model identifier, memory size, OS, UTC time and Git revision when run at the matching repository root. That revision describes the checkout. Rebuild after edits to measure the intended code. Unknown revisions and dirty trees cannot supply baseline values.
- Copied records with the same run ID and metric count once. Conflicting copies are rejected. Separate runs in one millisecond have distinct IDs. A metric absent from the most recent run is marked missing. Use `--aliases names.json` with a JSON object mapping earlier metric names directly to their current names. Alias chains are rejected.
- An exact-byte metric compares the full SHA-256 against the last clean result. A numeric threshold violation is flagged immediately. Other numeric checks compare against the median of five prior clean results. The noise estimate is the larger of 1.4826 times the median absolute deviation and 1% of the absolute median. Worsening by more than three noise units flags a regression. The command writes the report before returning nonzero when `--fail-on-regression` is set and a regression is found.
- The [suite’s Swift reference experiment](https://github.com/theisegoria/studio-suite/blob/main/STUDIO_BENCH.md) uses seed 761 with a fixed generator and 100 histories of 50 observations. The initial rule flagged 13 of 4,500 steady samples at 1% variability and 339 at 5%. It detected all deterministic shifts of four estimated noise units. With measurement noise, it detected 69.78% and 80.02% of four-standard-deviation shifts. Confirm noisy alerts with four independent repeats against the original five-run baseline.

## Device reviews from Haptic Preview

Haptic Preview on iPhone exports quick ratings and recorded trigger pulls as a `.hapticreview` bundle. Store one as benchmark records with gate `device-review`:

```sh
"$cli" import-review Review.hapticreview
```

In the app, choose **File → Import Device Review…** and then a history folder outside the review bundle. The app appends records to `.bench/history.jsonl` in that folder. On the command line, use `--out other.jsonl` to choose another history. Both paths reject a destination inside the source bundle, including a folder reached through a symbolic link. The importer checks the format and version, the size and SHA-256 of every listed file, and the counts and clip hashes in the manifest before writing. A bundle is stored once. Its capture ID is the run ID.

| Metric | Value |
|---|---|
| `haptic.review.file.bytes[<path>]` | Size of each payload file with its verified SHA-256 |
| `haptic.review.rating.felt`, `.strength`, `.match`, `.gain[<clip>, <mode>]` | One rating card. Strength and match run from 1 to 5. The gain is the trigger gain in trigger mode and the haptic gain otherwise |
| `haptic.review.sweep.samples`, `.duration`, `.fingerTravel`, `.armTravel`, `.peakLag`, `.designedPeak`, `.gain[<clip>, <side>]` | One slow trigger pull. Duration runs from the first recorded sample to the last in seconds, including gaps. A single sample has zero duration. Peak lag is the largest amount by which the finger led the trigger arm |
| `haptic.review.sideBySide.same`, `.bothWork[<row>, <clip>]` | One iPhone-against-Mac note |

Rating, sweep and side-by-side records carry the clip's SHA-256. A built-in preset has no file and so no hash. A repeated rating of one clip and mode in the same bundle gets a number after the mode. The machine columns describe the review setup: the iPhone model identifier, the controller's product name, the iOS version and the Haptic Preview version. The identifier is derived from the first two names only. The records carry no Git revision, so they never serve as a baseline and never raise a regression. Their direction is nominal. They are one person's notes on one setup. They are not calibration results and they do not change a project. Note text and raw sweep samples stay in the bundle, so keep it if you need them.

## Source and scope

The CLI uses the same `studio.bench` schema 1 implementation in each independent repository. [StudioBench.swift](../Sources/Kit/StudioBench.swift) has SHA-256 `2e55dec13b9b300c34e137936d57467dd37a99ce8ece87eefbcd85d8d371f041`. [BenchMeasurements.swift](../Sources/Kit/BenchMeasurements.swift) contains the tool-specific fixture and metric list. Device-review import lives in [DeviceReview.swift](../Sources/Kit/DeviceReview.swift). Tests cover threshold direction, machine separation, clean-history selection, duplicates, missing and renamed metrics, deterministic reporting and malformed input. Longer validation suites remain separate from these quick runs.
