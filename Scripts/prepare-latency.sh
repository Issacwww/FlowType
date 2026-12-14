#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest=.build/checks
app="$dest/PasteTarget.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>PasteTarget</string>
<key>CFBundleIdentifier</key><string>local.flowtype.pastetarget</string>
<key>CFBundleExecutable</key><string>PasteTarget</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -O Tests/PasteTarget.swift -o "$app/Contents/MacOS/PasteTarget"
codesign --force --sign - "$app"
say -v Tingting -r 210 -o "$dest/voice.aiff" '明天下午三点，跟 Alex 一起 review 这个 API。'
