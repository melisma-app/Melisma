<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">
    <img src="docs/assets/promo/melisma-readme-hero.png" alt="Melisma — Seamless ambient menu-bar fusion for macOS" width="100%" />
  </a>
</p>

<h1 align="center">Melisma</h1>

<p align="center">
  <strong>Seamless ambient menu-bar fusion and rounded-corner seam elimination for macOS.</strong><br />
  64-stop Display P3 contour · Canvas Anchor tint wash · 28pt &amp; 32pt corner fill · Zero telemetry · Free GPL-3.0
</p>

<p align="center">
  <a href="https://melisma-app.github.io/Melisma/">Website &amp; Interactive Preview</a> ·
  <a href="https://github.com/melisma-app/Melisma/releases/latest">Download v1.2.1</a> ·
  <a href="#installation">Homebrew</a> ·
  <a href="#privacy">Privacy</a>
</p>

<p align="center">
  <strong>English</strong> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.zh-Hant.md">繁體中文</a>
</p>

Melisma samples the top edge of your active window in its native display color space and renders a smooth, click-through 64-stop horizontal gradient directly behind the macOS menu bar and window corners—turning the sharp boundary between apps and the top bezel into one continuous surface.

---

## Visual Preview

<p align="center">
  <img src="docs/assets/promo/melisma-before-after.png" alt="Before and after comparison: Standard macOS translucent menu bar and corner wallpaper bleed vs Melisma 64-stop fusion" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/promo/melisma-spectrum-strip.png" alt="Four Melisma Display P3 modes: Split Light and Dark, Display P3 Wave, Dual Dark Studio, and OLED Black" width="100%" />
</p>

---

## Features

- **64-Stop Two-Stage Gaussian Contour**: Preserves localized horizontal color contours along the window seam while keeping the menu bar text zone calm and evenly blended.
- **Canvas Anchor (Liquid Glass Tint Wash)**: Low-frequency flat-weighted dominant canvas sampling (`64×40`) keeps menu bar luminance grounded to the app's true background when zoomed images or thumbnails hit the top edge, while gently tinting with live edge chroma—preserving sidebars and Split View panes.
- **Chroma-Preserving Contrast Guard**: Automatically adapts to macOS menu bar glyph polarity (Light Text / Dark Text) and dims overly bright titlebars without turning saturated colors into muddy gray.
- **Wallpaper Bleed Limiter**: Samples menu bar wallpaper luminance (column p85) and dynamically adjusts top opacity so bright wallpapers never leak through deep-dark apps.
- **Corner Seam Fill (Top 28pt / Bottom 32pt)**: Eliminates the tiny rounded-corner bleed gaps on notched and OLED/PROLED displays without touching foreground window corners.
- **Single-Pass Metal OKLab Spring Glow**: Renders on one SDR-locked Display P3 `CAMetalLayer` with a critically-damped 2nd-order OKLab spring (`ζ = 1.0`, `C¹` velocity continuity) and 1-LSB triangular dithering—zero `CGColor` allocations, auto-pausing to 0% GPU/CPU once settled, and seamlessly locking uniform solid titlebars with zero wallpaper bleed.
- **Event-Driven Smart Burst (0/s Idle) & Optional Live Stream**:
  - **Smart Burst (Default)**: Strictly event-driven `SCScreenshotManager.captureSampleBuffer` sampling (0 captures/sec at idle, ~0.1% CPU, zero `tccd`/`replayd` churn) with **no macOS screen-recording indicator**.
  - **Live Stream**: Optional continuous 24fps `SCStream` engine for ultra-low-latency live scrolling (clearly notes macOS's purple screen-recording indicator while active).
- **Smooth Theme Crossfade**: Transitions menu bar colors seamlessly when switching between Light and Dark Mode.
- **Multi-Display Aware**: Respects `Displays have separate Spaces` and never paints over barless secondary monitors.
- **Native & Auditable**: Pure Swift (7 source files, AppKit/CoreGraphics/Metal/ScreenCaptureKit/CryptoKit), zero third-party dependencies, zero background network requests (connects to GitHub only when you manually click Check for Updates), zero telemetry, zero `/tmp` writes in release builds.
- **Localized**: English (default), Korean, Japanese, Simplified Chinese, and Traditional Chinese (`en` / `ko` / `ja` / `zh-Hans` / `zh-Hant`).

---

## Requirements

- **Apple Silicon** Mac (`arm64`)
- **macOS 15.0** or later
- **Screen Recording** permission (used strictly on-device to read the top 6pt color strip of the active window)

---

## Installation

### Option 1: Homebrew Tap (Recommended)

Installs directly without Gatekeeper quarantine prompts:

```bash
brew install --cask --no-quarantine melisma-app/tap/melisma
```

### Option 2: GitHub Releases (DMG)

> [!IMPORTANT]
> **Why Gatekeeper warns on the free DMG**: Apple notarization requires a paid $99/yr Apple Developer Program account, so the free GPL-3.0 build is ad-hoc signed. All 7 Swift source files are auditable with zero dependencies and zero background network requests—or you can compile locally in one command (`./build.sh`).

1. Download `Melisma-1.2.1-arm64.dmg` from [Releases](https://github.com/melisma-app/Melisma/releases).
2. Drag **Melisma.app** into `/Applications`.
3. Clear the quarantine attribute once before opening (on Apple Silicon, ad-hoc signed downloads can show a false *"damaged"* prompt without an *Open Anyway* button):
   ```bash
   xattr -cr /Applications/Melisma.app
   ```
4. Launch Melisma and grant **Screen Recording** permission in **System Settings → Privacy & Security → Screen & System Audio Recording**, then click **Restart** in the Melisma popover.

### Option 3: Build from Source

Requires Xcode Command Line Tools (`swiftc`). No Xcode project or SwiftPM dependencies required.

```bash
git clone https://github.com/melisma-app/Melisma.git
cd Melisma

# Local dev build (installs to /Applications/Melisma.app and launches)
./build.sh

# Clean Release DMG + SHA-256 (outputs to dist/)
./scripts/release.sh oss
```

To build a notarized release with your own Apple Developer ID:

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="MelismaNotary" \
./scripts/release.sh notarize
```

*(If full Xcode is installed, `./scripts/build-icon.sh` also compiles a Light/Dark `Assets.car` asset catalog alongside the fallback `AppIcon.icns`.)*

---

## Privacy

- **On-Device & Zero Background Network**: All color sampling runs strictly on-device with zero telemetry or crash-reporting SDKs, and zero background network requests—Melisma connects to GitHub (`api.github.com` / `github.com`) only when you manually click **Check for Updates**, with strict SHA-256 verification before installing.
- **Minimal Capture Footprint**: Reads only a downsampled `6pt` top-edge strip and a low-res `64×40` canvas snapshot in memory to compute the color profile. Nothing is ever written to disk.
- **System HUD Exclusion**: Excludes macOS Control Center, Notification Center, Spotlight, and OSD overlays via `SCContentFilter` so system HUDs never taint menu bar colors.

---

## Architecture & Docs

- [`docs/sdk-and-architecture.md`](docs/sdk-and-architecture.md) — Core layer architecture and ScreenCaptureKit design
- [`docs/liquid-glass-internals.md`](docs/liquid-glass-internals.md) — macOS Tahoe Liquid Glass behavior & SDR locking notes
- [`docs/release-pipeline.md`](docs/release-pipeline.md) — OSS and notarized distribution pipeline
- [`docs/performance-optimization.md`](docs/performance-optimization.md) — Adaptive polling, popover render guarding, and idle CPU optimization

---

## License

Melisma is free software licensed under the **GNU General Public License v3.0** (`GPL-3.0`). See [`LICENSE`](LICENSE) for full terms.
