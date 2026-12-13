#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 || ! -f "$1/CTactile.framework/Headers/tactile.h" || ! -f "$1/CTactile.framework/CTactile" ]]; then
    echo "usage: $0 <directory containing the macOS CTactile.framework>" >&2
    exit 2
fi
sdk="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
mkdir -p build
work="$(mktemp -d "$PWD/build/controller.XXXXXXXX")"
mkdir -p "$work/sdk"
ditto "$sdk/CTactile.framework" "$work/sdk/CTactile.framework"
xcodebuild -project HapticComposer.xcodeproj -scheme HapticComposer -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) HC_ENABLE_CTACTILE' \
    "FRAMEWORK_SEARCH_PATHS=\$(inherited) \"$work/sdk\"" \
    'OTHER_LDFLAGS=$(inherited) -framework CTactile' \
    'LD_RUNPATH_SEARCH_PATHS=$(inherited) @executable_path/../Frameworks' \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= -quiet build
app="$work/Build/Products/Debug/Haptic Composer.app"
mkdir -p "$app/Contents/Frameworks"
ditto "$work/sdk/CTactile.framework" "$app/Contents/Frameworks/CTactile.framework"
echo "$app"
