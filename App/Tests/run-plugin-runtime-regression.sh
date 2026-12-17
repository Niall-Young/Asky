#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/PluginProbe.app"
mkdir -p "$app/Contents/MacOS"
cp -R "${ASKY_DERIVED_DATA:-build/DerivedData}/Build/Products/Debug/Asky.app/Contents/XPCServices" "$app/Contents/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.asky.PluginProbe</string>
<key>CFBundleExecutable</key><string>probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
xcrun swiftc -parse-as-library App/Sources/PluginRuntimeProtocol.swift App/Tests/PluginRuntimeRegression.swift -o "$app/Contents/MacOS/probe"
codesign -s - "$app"
codesign -d --entitlements - "$app/Contents/XPCServices/AskyPluginRuntime.xpc" | grep -q com.apple.security.app-sandbox
PluginSDK/bin/asky-plugin.mjs build examples/plugins/bookmarks
"$app/Contents/MacOS/probe" examples/plugins/bookmarks/build/package/dist/plugin.js
