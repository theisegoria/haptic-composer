#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 || ! -d "$1/CTactile.framework" ]]; then
    echo "usage: $0 <directory containing CTactile.framework>" >&2
    exit 2
fi
framework="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
mkdir -p build
work="$(mktemp -d "$PWD/build/tactile.XXXXXXXX")"
cleanup() {
    if [[ "$work" == "$PWD"/build/tactile.???????? && -d "$work" && ! -L "$work" ]]; then
        rm -f -- "$work/check"
    fi
}
trap cleanup EXIT
swift build -j 3 --product haptic-composer
cli="$(swift build -j 3 --show-bin-path)/haptic-composer"
"$cli" demo --out "$work/Rules.hapticrules"
"$cli" export "$work/Rules.hapticrules" --out "$work/Editable.tactilepattern"
"$cli" bake --rules "$work/Rules.hapticrules" --events Examples/ContactBench.json --library "$work/Library"
xcrun clang -std=c99 -Wall -Wextra -Werror -F "$framework" -framework CTactile \
    -Xlinker -rpath -Xlinker "$framework" Integrations/Tactile/verify.c -o "$work/check"
"$cli" press "$work/Rules.hapticrules" --material wood --out "$work/Press.hapticrules" > "$work/zones.json"
"$cli" trigger "$work/Press.hapticrules" --out "$work/Press.tactiletrigger"
"$work/check" "$work/Editable.tactilepattern" "$work/Library/contact-0001.tactilepattern" "$work/Library/dial.tactiletrigger" "$work/Press.tactiletrigger"
"$cli" bake --rules Examples/States.hapticrules --events Examples/ContactBench.json --library "$work/States"
"$work/check" "$work/Editable.tactilepattern" "$work/States/contact-0001.tactilepattern" "$work/States/dial.tactiletrigger" "$work/Press.tactiletrigger"
"$cli" bake --rules Examples/Tuned.hapticrules --profiles --materials wood --bpm 90 --breaths none \
    --proximity none --yield clips --library "$work/Tuned"
"$work/check" "$work/Tuned/heartbeat-090.tactilepattern" "$work/Tuned/yield-0001.tactilepattern" \
    "$work/States/dial.tactiletrigger" "$work/Tuned/press-0001.tactiletrigger" --tuned
