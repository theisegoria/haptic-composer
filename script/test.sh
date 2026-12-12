#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swift test -j 3
swift build -j 3
cli="$(swift build --show-bin-path)/haptic-composer"
example="$PWD/Examples/Sample.hapticrules"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
"$cli" demo --out "$work/Sample.hapticrules"
cmp "$example" "$work/Sample.hapticrules"
"$cli" inspect "$example"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.tactilepattern"
test -s "$work/Baked.tactilepattern" || test -d "$work/Baked.tactilepattern"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/Debug/Haptic Composer.app"
open -n -g --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$app" "$example"
for ((i=0;i<120;i++)); do
    if test -s "$work/render.txt"; then
        cat "$work/render.txt"
        grep -q 'Sample: Metal frame completed' "$work/render.txt"
        exit 0
    fi
    sleep 0.5
done
echo 'No Metal frame received from the sample document.' >&2
exit 1
