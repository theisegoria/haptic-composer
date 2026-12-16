#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
./script/check_press_host.sh
swift test -j 3
swift build -j 3
cli="$(swift build --show-bin-path)/haptic-composer"
example="$PWD/Examples/Sample.hapticrules"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
trap 'rm -f "$work/timing-host" "$work/burst.s8"' EXIT
"$cli" render Examples/States.hapticrules --events Examples/ReleaseBurst.json --out "$work/burst.s8"
"$cli" timing Examples/States.hapticrules --events Examples/ReleaseBurst.json --json > "$work/timing.json"
cc -std=c99 -O2 -Wall -Wextra -Werror -IRuntime Examples/replay_timing.c Runtime/hc.c -lm -o "$work/timing-host"
"$work/timing-host" "$work/burst.s8"
"$cli" demo --out "$work/Sample.hapticrules"
cmp "$example" "$work/Sample.hapticrules"
"$cli" inspect "$example"
./script/test_history.sh "$cli"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.tactilepattern"
test -s "$work/Baked.tactilepattern" || test -d "$work/Baked.tactilepattern"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/Debug/Haptic Composer.app"
"$app/Contents/MacOS/haptic-composer" timing Examples/States.hapticrules --events Examples/ReleaseBurst.json --json > "$work/embedded-timing.json"
cmp "$work/timing.json" "$work/embedded-timing.json"
"$cli" events import Examples/States.hapticrules Examples/ReleaseBurst.json --out "$work/Sequence.hapticrules"
"$app/Contents/MacOS/haptic-composer" events export "$work/Sequence.hapticrules" --out "$work/Extracted.json"
cmp Examples/ReleaseBurst.json "$work/Extracted.json"
"$app/Contents/MacOS/haptic-composer" timing "$work/Sequence.hapticrules" --json > "$work/sequence-timing.json"
cmp "$work/timing.json" "$work/sequence-timing.json"
# Compare the independent SwiftPM and Xcode products before launching the app.
"$cli" inspect "$example" > "$work/swiftpm.json"
"$app/Contents/MacOS/haptic-composer" inspect "$example" > "$work/xcode.json"
cmp "$work/swiftpm.json" "$work/xcode.json"
"$cli" press "$example" --material wood --depths-um 0,2,7,16,29,49,75,106,141,180 \
    --yield-n 450 --on-yield break --out "$work/Press.hapticrules" > "$work/Press.json"
"$app/Contents/MacOS/haptic-composer" press-sweep "$work/Press.hapticrules" > "$work/Embedded.json"
"$cli" press-sweep "$work/Press.hapticrules" > "$work/Sweep.json"
cmp "$work/Sweep.json" "$work/Embedded.json"
test "$(plutil -extract clicks raw "$work/Sweep.json")" == 1
test "$(plutil -extract finalOff raw "$work/Sweep.json")" == true
open -n -g -a "$app" --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$work/Sample.hapticrules"
for ((i=0;i<180;i++)); do
    if test -s "$work/render.txt" && test -s "$work/render.txt.pid"; then
        pid="$(cat "$work/render.txt.pid")"
        if ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/render.txt"
            grep -q 'Sample: Metal frame completed' "$work/render.txt"
            echo 'Verified test application exit.'
            exit 0
        fi
    fi
    sleep 0.5
done
echo 'Sample rendering or application shutdown timed out.' >&2
exit 1
