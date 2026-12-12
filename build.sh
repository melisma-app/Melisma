#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="/Applications/Melisma.app"
BIN_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

pkill -x Melisma 2>/dev/null || true
rm -rf "$ROOT/build/Melisma.app"
mkdir -p "$BIN_DIR" "$RES_DIR"
cp "$ROOT/Info.plist" "$APP_DIR/Contents/Info.plist"

if [[ -d "$ROOT/Resources" ]]; then
  rm -rf "$RES_DIR"
  mkdir -p "$RES_DIR"
  cp -R "$ROOT/Resources/." "$RES_DIR/"
fi

if [[ -f "$RES_DIR/Assets.car" ]]; then
  /usr/libexec/PlistBuddy -c 'Delete :CFBundleIconName' "$APP_DIR/Contents/Info.plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string AppIcon' "$APP_DIR/Contents/Info.plist"
fi

swiftc \
  -O \
  -D DEBUG \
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
  -o "$BIN_DIR/Melisma"

SIGN_ID="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')"
fi
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | awk -F'"' '/Melisma Dev/{print $2; exit}')"
fi
if [[ -n "$SIGN_ID" && "$SIGN_ID" != "-" ]]; then
  codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"
  echo "Signed with identity: $SIGN_ID"
else
  codesign --force --deep --sign - "$APP_DIR"
  echo "Signed ad-hoc (-)"
fi

codesign --verify --deep --strict "$APP_DIR"
open -g "$APP_DIR"
echo "Installed & launched: $APP_DIR"
