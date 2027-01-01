#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:?Usage: bash Tests/run-indexeddb-smoke.sh SIMULATOR_UDID}
bundle=local.jrmusic.IndexedDBSmoke
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/IndexedDBSmoke.app"
mkdir -p "$app"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>IndexedDBSmoke</string>
<key>CFBundleIdentifier</key><string>local.jrmusic.IndexedDBSmoke</string>
<key>CFBundleName</key><string>IndexedDBSmoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
<key>MinimumOSVersion</key><string>17.0</string>
<key>UIDeviceFamily</key><array><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
arch=$(uname -m)
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -swift-version 5 -target "$arch-apple-ios17.0-simulator" -sdk "$sdk" -parse-as-library Sources/IndexedAudioStore.swift Tests/IndexedDBSmokeApp.swift -o "$app/IndexedDBSmoke"
codesign --force --sign - "$app"
xcrun simctl bootstatus "$device" -b
xcrun simctl terminate "$device" "$bundle" 2>/dev/null || true
xcrun simctl install "$device" "$app"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
report="$container/Documents/smoke-result.txt"
phase() {
    local mode=$1
    shift
    rm -f "$report"
    xcrun simctl launch "$device" "$bundle" "$@"
    for ((i=0; i<60; i++)); do
        if [[ -f "$report" ]]; then
            cat "$report"
            grep -qx "PASS $mode 524289 bytes" "$report"
            return
        fi
        sleep 1
    done
    echo "Timed out waiting for IndexedDB smoke test: $mode" >&2
    return 1
}
phase write --write
xcrun simctl terminate "$device" "$bundle"
phase read --read-only
xcrun simctl terminate "$device" "$bundle"
