#!/usr/bin/env bash
set -euo pipefail

# Generates Melisma v8 Light/Dark app icons:
#  - Always builds Resources/AppIcon.icns (fallback icon; defaults to dark, override via ICON_FALLBACK=light)
#  - Builds an Apple-spec macOS AppIcon.xcassets (Light = any, Dark = luminosity:dark)
#  - Compiles Resources/Assets.car automatically when Xcode's `actool` is available
# Optional args:
#   PREVIEW_DIR=/path/to/dir ./scripts/build-icon.sh   (exports melisma-dark-1024.png & melisma-light-1024.png)
#   EXPORT_XCASSETS=/path/to/AppIcon.xcassets ./scripts/build-icon.sh

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RES_DIR="$ROOT/Resources"
OUT_ICNS="$RES_DIR/AppIcon.icns"
OUT_CAR="$RES_DIR/Assets.car"
FALLBACK_VARIANT="${ICON_FALLBACK:-dark}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

DARK_PNG="$TMP_DIR/melisma-dark-1024.png"
LIGHT_PNG="$TMP_DIR/melisma-light-1024.png"
ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
XCASSETS_DIR="$TMP_DIR/AppIcon.xcassets"
APPICONSET_DIR="$XCASSETS_DIR/AppIcon.appiconset"

mkdir -p "$RES_DIR" "$ICONSET_DIR" "$APPICONSET_DIR"

swift - "$DARK_PNG" "$LIGHT_PNG" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

// Usage: swift render-melisma-v8.swift <dark.png> <light.png>
guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: swift render-melisma-v8.swift <dark.png> <light.png>\n", stderr)
    exit(1)
}

let outDark = CommandLine.arguments[1]
let outLight = CommandLine.arguments[2]
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

func p3(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

func gray(_ v: CGFloat, _ a: CGFloat = 1.0, cool: CGFloat = 0.0) -> CGColor {
    p3(max(0, min(1, v - cool * 0.4)), v, max(0, min(1, v + cool)), a)
}

func makeMacOSSquircle(in rect: CGRect) -> CGPath {
    let r = rect.width * 0.2237
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

func render(to path: String, isLight: Bool) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: size * 4,
        bitsPerPixel: 32
    ), let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
        fatalError("bitmap/ctx failed")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeMacOSSquircle(in: iconRect)

    // Locked Apple Concentric Grid (88px module, 76px light, R = 126px)
    let module: CGFloat = 88.0
    let diameter: CGFloat = 76.0
    let radius: CGFloat = diameter / 2.0
    let spacing: CGFloat = diameter * (20.0 / 12.0)
    let winCornerR: CGFloat = module + radius // 126
    let winLeft: CGFloat = iconRect.minX + module // 188
    let winTop: CGFloat = 552.0
    let redCenterX: CGFloat = winLeft + winCornerR // 314
    let redCenterY: CGFloat = winTop - winCornerR  // 426

    // Radial origin anchored in bottom-right (deep inside the app window), radiating toward top-left
    let radialOrigin = CGPoint(x: iconRect.maxX - 36, y: iconRect.minY + 36) // (888, 136)
    let radialStartR: CGFloat = 140.0
    let radialEndR: CGFloat = 1080.0

    let winPath = CGMutablePath()
    winPath.move(to: CGPoint(x: winLeft, y: iconRect.minY - 60))
    winPath.addLine(to: CGPoint(x: winLeft, y: winTop - winCornerR))
    winPath.addArc(
        center: CGPoint(x: redCenterX, y: redCenterY),
        radius: winCornerR,
        startAngle: .pi,
        endAngle: .pi / 2.0,
        clockwise: true
    )
    winPath.addLine(to: CGPoint(x: iconRect.maxX + 60, y: winTop))
    winPath.addLine(to: CGPoint(x: iconRect.maxX + 60, y: iconRect.minY - 60))
    winPath.closeSubpath()

    let winStrokePath = CGMutablePath()
    winStrokePath.move(to: CGPoint(x: winLeft, y: iconRect.minY - 10))
    winStrokePath.addLine(to: CGPoint(x: winLeft, y: winTop - winCornerR))
    winStrokePath.addArc(
        center: CGPoint(x: redCenterX, y: redCenterY),
        radius: winCornerR,
        startAngle: .pi,
        endAngle: .pi / 2.0,
        clockwise: true
    )
    winStrokePath.addLine(to: CGPoint(x: iconRect.maxX + 10, y: winTop))

    // 1. Standard macOS Dock drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 32, color: p3(0, 0, 0, isLight ? 0.24 : 0.36))
    ctx.setFillColor(isLight ? gray(0.92) : gray(0.08))
    ctx.addPath(squircle)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 2. Backdrop: radial emission from bottom-right (app core) outward to top-left
    if !isLight {
        if let bgRad = CGGradient(
            colorsSpace: cs,
            colors: [
                gray(0.055, 1.0, cool: 0.006),
                gray(0.095, 1.0, cool: 0.008),
                gray(0.185, 1.0, cool: 0.011),
                gray(0.370, 1.0, cool: 0.014),
                gray(0.610, 1.0, cool: 0.014),
                gray(0.790, 1.0, cool: 0.011),
            ] as CFArray,
            locations: [0.00, 0.34, 0.52, 0.70, 0.87, 1.00]
        ) {
            ctx.drawRadialGradient(
                bgRad,
                startCenter: radialOrigin,
                startRadius: radialStartR,
                endCenter: radialOrigin,
                endRadius: radialEndR,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    } else {
        if let bgRad = CGGradient(
            colorsSpace: cs,
            colors: [
                gray(0.995, 1.0, cool: 0.003),
                gray(0.975, 1.0, cool: 0.004),
                gray(0.925, 1.0, cool: 0.007),
                gray(0.835, 1.0, cool: 0.011),
                gray(0.730, 1.0, cool: 0.014),
                gray(0.640, 1.0, cool: 0.015),
            ] as CFArray,
            locations: [0.00, 0.34, 0.52, 0.70, 0.87, 1.00]
        ) {
            ctx.drawRadialGradient(
                bgRad,
                startCenter: radialOrigin,
                startRadius: radialStartR,
                endCenter: radialOrigin,
                endRadius: radialEndR,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }

    // 3. Foreground rounded macOS window sharing the same bottom-right radial origin
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: -4, height: -8),
        blur: isLight ? 24 : 28,
        color: p3(0, 0, 0, isLight ? 0.12 : 0.46)
    )
    ctx.setFillColor(isLight ? gray(0.985) : gray(0.06))
    ctx.addPath(winPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(winPath)
    ctx.clip()

    if !isLight {
        if let winRad = CGGradient(
            colorsSpace: cs,
            colors: [
                gray(0.035, 1.0, cool: 0.005),
                gray(0.068, 1.0, cool: 0.007),
                gray(0.115, 1.0, cool: 0.009),
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                winRad,
                startCenter: radialOrigin,
                startRadius: 80,
                endCenter: radialOrigin,
                endRadius: 820,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    } else {
        if let winRad = CGGradient(
            colorsSpace: cs,
            colors: [
                gray(1.000, 1.0, cool: 0.002),
                gray(0.982, 1.0, cool: 0.004),
                gray(0.955, 1.0, cool: 0.006),
            ] as CFArray,
            locations: [0.0, 0.58, 1.0]
        ) {
            ctx.drawRadialGradient(
                winRad,
                startCenter: radialOrigin,
                startRadius: 80,
                endCenter: radialOrigin,
                endRadius: 820,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }

    // 4. Pure flat native macOS traffic lights (12:20 ratio, strictly concentric)
    let flatLights: [(fill: CGColor, stroke: CGColor)] = [
        (p3(1.00, 0.373, 0.341, 1.0), p3(0.86, 0.25, 0.22, 0.38)),
        (p3(0.996, 0.737, 0.180, 1.0), p3(0.85, 0.60, 0.08, 0.38)),
        (p3(0.157, 0.784, 0.251, 1.0), p3(0.08, 0.62, 0.15, 0.38)),
    ]

    for (idx, light) in flatLights.enumerated() {
        let cx = redCenterX + CGFloat(idx) * spacing
        let rect = CGRect(x: cx - radius, y: redCenterY - radius, width: diameter, height: diameter)
        ctx.setFillColor(light.fill)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(light.stroke)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))
    }

    ctx.restoreGState()

    // 5. Delicate radial-aware window corner specular rim
    ctx.saveGState()
    ctx.addPath(winStrokePath.copy(strokingWithWidth: 2.5, lineCap: .round, lineJoin: .round, miterLimit: 4))
    ctx.clip()
    let rimColors: [CGColor] = isLight
        ? [p3(1, 1, 1, 0.50), p3(1, 1, 1, 0.85), p3(1, 1, 1, 0.98)]
        : [p3(1, 1, 1, 0.12), p3(1, 1, 1, 0.28), p3(1, 1, 1, 0.42)]
    if let rimGrad = CGGradient(colorsSpace: cs, colors: rimColors as CFArray, locations: [0.0, 0.65, 1.0]) {
        ctx.drawLinearGradient(
            rimGrad,
            start: CGPoint(x: iconRect.maxX, y: iconRect.minY),
            end: CGPoint(x: winLeft, y: winTop),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(winStrokePath)
    ctx.setStrokeColor(p3(0, 0, 0, isLight ? 0.08 : 0.22))
    ctx.setLineWidth(1.2)
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Clean thin squircle edge finish
    let innerSquircle = makeMacOSSquircle(in: iconRect.insetBy(dx: 1.0, dy: 1.0))
    ctx.saveGState()
    ctx.addPath(innerSquircle)
    ctx.setLineWidth(2.0)
    ctx.setStrokeColor(isLight ? p3(0, 0, 0, 0.08) : p3(1, 1, 1, 0.16))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else { fatalError("png failed") }
    try! pngData.write(to: URL(fileURLWithPath: path))
}

render(to: outDark, isLight: false)
render(to: outLight, isLight: true)
SWIFT

if [[ -n "${PREVIEW_DIR:-}" ]]; then
  mkdir -p "$PREVIEW_DIR"
  cp "$DARK_PNG" "$PREVIEW_DIR/melisma-dark-1024.png"
  cp "$LIGHT_PNG" "$PREVIEW_DIR/melisma-light-1024.png"
fi

# 1. Build fallback AppIcon.icns
if [[ "$FALLBACK_VARIANT" == "light" ]]; then
  FALLBACK_SRC="$LIGHT_PNG"
else
  FALLBACK_SRC="$DARK_PNG"
fi

declare -a ICNS_SIZES=(
  "16:icon_16x16.png"
  "32:icon_16x16@2x.png"
  "32:icon_32x32.png"
  "64:icon_32x32@2x.png"
  "128:icon_128x128.png"
  "256:icon_128x128@2x.png"
  "256:icon_256x256.png"
  "512:icon_256x256@2x.png"
  "512:icon_512x512.png"
  "1024:icon_512x512@2x.png"
)

for entry in "${ICNS_SIZES[@]}"; do
  px="${entry%%:*}"
  name="${entry#*:}"
  sips -z "$px" "$px" "$FALLBACK_SRC" --out "$ICONSET_DIR/$name" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$OUT_ICNS"
echo "Generated fallback icon ($FALLBACK_VARIANT): $OUT_ICNS"

# 2. Build macOS Light/Dark AppIcon.xcassets for Assets.car compilation
cat > "$XCASSETS_DIR/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

declare -a SLOT_SPECS=(
  "16x16:1x:16"
  "16x16:2x:32"
  "32x32:1x:32"
  "32x32:2x:64"
  "128x128:1x:128"
  "128x128:2x:256"
  "256x256:1x:256"
  "256x256:2x:512"
  "512x512:1x:512"
  "512x512:2x:1024"
)

IMAGES_JSON=""
for spec in "${SLOT_SPECS[@]}"; do
  IFS=':' read -r pt scale px <<< "$spec"
  light_file="icon_light_${pt}_${scale}.png"
  dark_file="icon_dark_${pt}_${scale}.png"
  sips -z "$px" "$px" "$LIGHT_PNG" --out "$APPICONSET_DIR/$light_file" >/dev/null
  sips -z "$px" "$px" "$DARK_PNG" --out "$APPICONSET_DIR/$dark_file" >/dev/null

  [[ -n "$IMAGES_JSON" ]] && IMAGES_JSON+=","
  IMAGES_JSON+="
    {
      \"filename\" : \"${light_file}\",
      \"idiom\" : \"mac\",
      \"scale\" : \"${scale}\",
      \"size\" : \"${pt}\"
    },
    {
      \"appearances\" : [
        {
          \"appearance\" : \"luminosity\",
          \"value\" : \"dark\"
        }
      ],
      \"filename\" : \"${dark_file}\",
      \"idiom\" : \"mac\",
      \"scale\" : \"${scale}\",
      \"size\" : \"${pt}\"
    }"
done

cat > "$APPICONSET_DIR/Contents.json" <<JSON
{
  "images" : [${IMAGES_JSON}
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

if [[ -n "${EXPORT_XCASSETS:-}" ]]; then
  rm -rf "$EXPORT_XCASSETS"
  mkdir -p "$(dirname "$EXPORT_XCASSETS")"
  cp -R "$XCASSETS_DIR" "$EXPORT_XCASSETS"
  echo "Exported asset catalog: $EXPORT_XCASSETS"
fi

if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool \
    --compile "$RES_DIR" \
    --app-icon AppIcon \
    --minimum-deployment-target 15.0 \
    --platform macosx \
    --output-partial-info-plist "$TMP_DIR/assetcatalog.plist" \
    "$XCASSETS_DIR" >/dev/null
  echo "Compiled Light/Dark asset catalog: $OUT_CAR"
else
  rm -f "$OUT_CAR"
  echo "Note: Xcode 'actool' not found (Command Line Tools only); skipped Assets.car compilation (using fallback AppIcon.icns)."
fi
