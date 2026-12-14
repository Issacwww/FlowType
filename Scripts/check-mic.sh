#!/bin/bash
# Optional real-device test, deliberately separate from the silent test suite.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d .build/mic.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
app="$work/FlowType.app"
mkdir -p "$app/Contents/MacOS"
cp App/Info.plist "$app/Contents/"
swiftc -warnings-as-errors -swift-version 5 -target arm64-apple-macosx15.0 -O App/Audio.swift App/Localization.swift Tests/LiveMic.swift -o "$app/Contents/MacOS/FlowType"
Scripts/sign.sh "$app"
"$app/Contents/MacOS/FlowType"
