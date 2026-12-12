#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-release}
swift build -c "$mode"
bin=$(swift build -c "$mode" --show-bin-path)
app="${OFFLOAD_OUTPUT_DIR:-dist}/Offload.app"
bundle="$app/Contents"
mkdir -p "$bundle/MacOS"
cp "$bin/Offload" "$bundle/MacOS/Offload"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.offload.manager</string>
<key>CFBundleName</key><string>Offload</string>
<key>CFBundleExecutable</key><string>Offload</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
if [[ -n "${OFFLOAD_GOOGLE_CLIENT_JSON:-}" ]]; then
  mkdir -p "$bundle/Resources"
  cp "$OFFLOAD_GOOGLE_CLIENT_JSON" "$bundle/Resources/GoogleDesktopClient.json"
fi
codesign --force --sign - "$app"
