#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-oss}"
if [[ "$MODE" != "oss" && "$MODE" != "notarize" ]]; then
  echo "Usage: $0 [oss|notarize]" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT/dist"
ARCH="arm64"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist")"
APP_NAME="Melisma"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
BIN_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SHA_PATH="${DMG_PATH}.sha256"

if [[ ! -f "$ROOT/Resources/AppIcon.icns" ]]; then
  echo "AppIcon.icns missing; generating via scripts/build-icon.sh..."
  "$ROOT/scripts/build-icon.sh"
fi

rm -rf "$APP_DIR" "$DMG_PATH" "$SHA_PATH"
mkdir -p "$BIN_DIR" "$RES_DIR"

cp "$ROOT/Info.plist" "$APP_DIR/Contents/Info.plist"
cp -R "$ROOT/Resources/." "$RES_DIR/"

if [[ -f "$RES_DIR/Assets.car" ]]; then
  /usr/libexec/PlistBuddy -c 'Delete :CFBundleIconName' "$APP_DIR/Contents/Info.plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$APP_DIR/Contents/Info.plist"
fi

echo "Compiling ${APP_NAME} ${VERSION} (${ARCH}, Release -O, no DEBUG)..."
swiftc \
  -O \
  -target arm64-apple-macosx15.0 \
  -framework AppKit \
  -framework CoreGraphics \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework CryptoKit \
  -framework Metal \
  -framework QuartzCore \
  -framework ScreenCaptureKit \
  -framework ServiceManagement \
  -framework SwiftUI \
  "$ROOT/Sources/BackingOverlay.swift" \
  "$ROOT/Sources/ColorSampler.swift" \
  "$ROOT/Sources/ControlPopover.swift" \
  "$ROOT/Sources/LiveColorStream.swift" \
  "$ROOT/Sources/Localization.swift" \
  "$ROOT/Sources/UpdateChecker.swift" \
  "$ROOT/Sources/main.swift" \
  -o "$BIN_DIR/$APP_NAME"

# Privacy hygiene check: ensure zero /tmp debug paths leaked into Release binary.
if strings "$BIN_DIR/$APP_NAME" | grep -q '/tmp/'; then
  echo "ERROR: Debug /tmp/ path found in Release binary!" >&2
  exit 1
fi

if [[ "$MODE" == "notarize" ]]; then
  DEVELOPER_ID="${DEVELOPER_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
  NOTARY_PROFILE="${NOTARY_PROFILE:-MelismaNotary}"
  if [[ -z "$DEVELOPER_ID" ]]; then
    echo "ERROR: No 'Developer ID Application' signing identity found. Set DEVELOPER_ID or install certificate." >&2
    exit 1
  fi
  echo "Signing with Developer ID (Hardened Runtime): $DEVELOPER_ID"
  codesign \
    --force \
    --deep \
    --options runtime \
    --timestamp \
    --entitlements "$ROOT/Entitlements.plist" \
    --sign "$DEVELOPER_ID" \
    "$APP_DIR"
else
  SIGN_ID="${SIGN_IDENTITY:--}"
  if [[ "$SIGN_ID" == "-" ]]; then
    echo "Signing ad-hoc (-) for OSS release..."
  else
    echo "Signing with identity: $SIGN_ID"
  fi
  codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"

# Stage clean DMG with /Applications drop link
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -R "$APP_DIR" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"
touch "$STAGE_DIR/.metadata_never_index"

echo "Creating DMG: $DMG_PATH"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

if [[ "$MODE" == "notarize" ]]; then
  echo "Signing DMG..."
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG_PATH"
  echo "Submitting to Apple Notary Service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "Stapling notarization ticket..."
  xcrun stapler staple "$DMG_PATH"
  echo "Assessing Gatekeeper status..."
  spctl -a -t open --context context:primary-signature -vvv "$DMG_PATH"
fi

(
  cd "$DIST_DIR"
  shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256"
)

SHA256="$(awk '{print $1}' "$SHA_PATH")"
echo ""
echo "Release build complete ($MODE):"
echo "  App:    $APP_DIR"
echo "  DMG:    $DMG_PATH"
echo "  SHA256: $SHA256"
echo "  File:   $SHA_PATH"
