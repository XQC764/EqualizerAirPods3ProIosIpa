#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEAM_ID="${TEAM_ID:-}"
BUNDLE_ID="${BUNDLE_ID:-}"
EXPORT_METHOD="${EXPORT_METHOD:-development}"

if [[ -z "$TEAM_ID" || -z "$BUNDLE_ID" ]]; then
  echo "Usage: TEAM_ID=YOUR_APPLE_TEAM_ID BUNDLE_ID=com.yourname.pulseeq ./build-ipa.sh" >&2
  echo "Optional: EXPORT_METHOD=development (default), ad-hoc, or app-store-connect" >&2
  exit 2
fi

command -v xcodebuild >/dev/null 2>&1 || {
  echo "xcodebuild is required. Run this script on a Mac with Xcode installed." >&2
  exit 2
}

ARCHIVE_PATH="$ROOT_DIR/build/PulseEQ.xcarchive"
EXPORT_DIR="$ROOT_DIR/build/ipa"
OPTIONS_PATH="$ROOT_DIR/build/ExportOptions.plist"
mkdir -p "$ROOT_DIR/build" "$EXPORT_DIR"

cat > "$OPTIONS_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>${EXPORT_METHOD}</string>
  <key>teamID</key><string>${TEAM_ID}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>stripSwiftSymbols</key><true/>
</dict>
</plist>
PLIST

xcodebuild \
  -project "$ROOT_DIR/PulseEQ.xcodeproj" \
  -scheme PulseEQ \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  archive

xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$OPTIONS_PATH" \
  -allowProvisioningUpdates

echo "IPA export complete. Check: $EXPORT_DIR"
