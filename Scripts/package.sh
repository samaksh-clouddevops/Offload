#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-release}
swift build -c "$mode"
bin=$(swift build -c "$mode" --show-bin-path)
app="${OFFLOAD_OUTPUT_DIR:-dist}/Offload.app"
bundle="$app/Contents"
if [[ -z "${OFFLOAD_GOOGLE_CLIENT_JSON:-}" && -e "$bundle/Resources/GoogleDesktopClient.json" ]]; then
  echo 'Existing package contains a Google client. Use a fresh OFFLOAD_OUTPUT_DIR or specify the client explicitly.' >&2
  exit 1
fi
mkdir -p "$bundle/MacOS"
mkdir -p "$bundle/Resources"
iconset="$(swift build -c "$mode" --show-bin-path)/Offload.iconset"
mkdir -p "$iconset"
swift Scripts/Icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$bundle/Resources/Offload.icns"
cp "$bin/Offload" "$bundle/MacOS/Offload"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.offload.manager</string>
<key>CFBundleName</key><string>Offload</string>
<key>CFBundleIconFile</key><string>Offload.icns</string>
<key>CFBundleExecutable</key><string>Offload</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
if [[ -n "${OFFLOAD_PICKER_URL:-}" ]]; then
  if [[ ! "$OFFLOAD_PICKER_URL" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._/-]*)?$ ]]; then
    echo 'Use an approved HTTPS Picker page without credentials, query parameters or fragments.' >&2
    exit 1
  fi
  plutil -insert OffloadPickerURL -string "$OFFLOAD_PICKER_URL" "$bundle/Info.plist"
fi
plutil -lint "$bundle/Info.plist"
if [[ -n "${OFFLOAD_GOOGLE_CLIENT_JSON:-}" ]]; then
  mkdir -p "$bundle/Resources"
  cp "$OFFLOAD_GOOGLE_CLIENT_JSON" "$bundle/Resources/GoogleDesktopClient.json"
fi
if [[ -n "${OFFLOAD_SIGNING_IDENTITY:-}" && "$OFFLOAD_SIGNING_IDENTITY" != '-' ]]; then
  codesign --force --options runtime --sign "$OFFLOAD_SIGNING_IDENTITY" "$app"
else
  echo 'Development build: ad-hoc signing does not guarantee Keychain continuity across updates.' >&2
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
