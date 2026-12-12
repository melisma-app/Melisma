# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Stack

static HTML/CSS/JS (GitHub Pages deploy target; paired with high-resolution rendered promo thumbnails, Open Graph card, and README visual assets exported from the same visual system).

## Users

- Primary users: Apple Silicon Mac users on macOS 15+ (especially MacBook Pro 14"/16" notched OLED/Liquid Retina XDR owners, designers, developers, and macOS craft enthusiasts browsing GitHub, r/macapps, Product Hunt, and X).
- Situation & job: Working across light and dark native/web apps where macOS's translucent menu bar and rounded window corners create an abrupt luminance seam or bright wallpaper bleed against the top bezel; they want a zero-clutter, native, auditable utility that makes the menu bar and corners visually continuous with the active window without degrading text legibility or triggering constant screen-recording indicators.

## Product Purpose

Melisma is a free, open-source (`GPL-3.0`) macOS menu-bar utility that samples the top `6pt` strip of the active window in its native Display P3 color space and paints a click-through, 64-stop two-stage Gaussian horizontal gradient directly behind the macOS menu bar and window corners (`28pt` top / `32pt` bottom). Success for the web surface and promotional visuals means a first-time visitor immediately sees the before/after seam elimination, trusts the native on-device privacy architecture, and installs via DMG or Homebrew (`brew install --cask --no-quarantine melisma-app/tap/melisma`).

## Positioning

Unlike static black-bar hiders or flat single-color menu-bar tinters, Melisma computes a 64-stop horizontal contour directly from the active window's live top edge with chroma-preserving contrast guarding, uniform solid-bar locking, and column-p85 wallpaper bleed limiting—rendered on a single SDR-locked Display P3 `CAMetalLayer` with a critically-damped OKLab spring, and running by default in an event-driven `SCScreenshotManager` Smart Burst mode (0 captures/sec at idle) that leaves **no persistent macOS screen-recording indicator** (with an optional 24fps `SCStream` Live Stream engine), built in pure Swift/AppKit/CoreGraphics/Metal/ScreenCaptureKit/CryptoKit with zero third-party dependencies and zero background network requests (connects to GitHub only when you manually click Check for Updates).

## Operating Context

- Discovery channels: GitHub repository (`melisma-app/Melisma`), GitHub Pages landing page, GitHub README, social preview cards (X / Reddit r/macapps / Product Hunt).
- Runtime environment: Apple Silicon (`arm64`), macOS 15.0+, requires Screen Recording permission solely on-device; ad-hoc signed OSS release (`xattr -cr /Applications/Melisma.app` or Homebrew `--no-quarantine`).
- Localization: English (default), Korean, Japanese, Simplified Chinese, Traditional Chinese (`en`, `ko`, `ja`, `zh-Hans`, `zh-Hant`).

## Capabilities and Constraints

- Confirmed v1.2.0 capabilities:
  - 64-stop two-stage Gaussian horizontal contour + continuous Uniform Solid Top-Bar Lock (zero wallpaper bleed on solid dark/light chrome)
  - Single-pass Display P3 SDR `CAMetalLayer` + runtime-compiled MSL fragment shader + critically-damped 2nd-order OKLab spring + 1-LSB triangular dithering (`CAMetalDisplayLink` 60Hz / 30Hz LPM, auto-pauses to 0% when converged)
  - Chroma-preserving Contrast Guard (adapts to Light/Dark menu-bar glyph polarity)
  - Wallpaper Bleed Limiter (column p85 sampling) + Z-order occlusion filtering (`VisibleWindowSegment`)
  - Top `28pt` / Bottom `32pt` corner seam fill without touching foreground window corners (`sharingType = .none`)
  - Event-driven unified `SCScreenshotManager.captureSampleBuffer` Smart Burst (default, 0 captures/sec at idle, no screen-recording indicator) + optional 24fps `SCStream` Live Stream
  - Multi-display aware (`Displays have separate Spaces`)
  - System HUD exclusion via `SCContentFilter` (Control Center, Notification Center, Spotlight, OSD)
  - Manual in-app Check for Updates & one-click Update & Relaunch (`UpdateChecker.swift`) with GitHub HTTPS allowlist and `CryptoKit` SHA-256 DMG verification
  - On-device color processing, zero background network requests (GitHub update check only on explicit user click), zero analytics, zero `/tmp` writes in release builds
- Hard constraints for promotional visuals and web surfaces:
  - Strict privacy masking: personal portraits/avatars and Safari personal information (tabs, bookmarks, URLs, account icons) in screenshots and video must remain masked/redacted.
  - Do NOT push to GitHub during this task (local repo only).
  - Do NOT invent commercial claims, testimonials, download counts, benchmarks, or Apple notarization status (free OSS v1.2.0 build is ad-hoc signed; Gatekeeper `xattr` / `--no-quarantine` note is factual).

## Brand Commitments

- Name: **Melisma** (musical term: a single syllable flowing smoothly across multiple notes — reflected in the seamless color continuity across window boundaries).
- Confirmed icon asset: Melisma v8 Light/Dark macOS squircle icon generated programmatically by `scripts/build-icon.sh` (Apple concentric grid, radial chromatic flow from inside the window corner outward through the top bezel).
- Anti-slop commitment: Zero generic "AI SaaS dark glow" clichés; visual presentation must feel genuinely crafted for macOS design-literate users.

## Evidence on Hand

- Source code & documentation in repository (`Sources/`, `README.md`, `docs/sdk-and-architecture.md`, `docs/liquid-glass-internals.md`, `docs/release-pipeline.md`, `docs/performance-optimization.md`).
- Release artifact: `dist/Melisma-1.2.0-arm64.dmg` (`1.7 MB`).
- Programmatic Light/Dark v8 app icon generator: `scripts/build-icon.sh`.
- Raw MacBook Pro 14" Retina (`3024x1986`) screenshots and screen recording on Desktop (`2026-12-04 16:18–16:42`), pending privacy masking and frame extraction.
- Absences (must not fabricate): no third-party press quotes, user testimonials, star/download counts, or Apple notarization badge.

## Product Principles

1. **Show the seam disappearing, don't explain it in prose.** A single honest before/after or live visual demonstration carries more proof than feature checklists.
2. **Respect the Mac's native craft.** Communicate technical rigor (Display P3, 64-stop contour, zero dependencies) with clarity and precision rather than marketing hype.
3. **Radical transparency on permissions and signing.** Explain Screen Recording usage (`6pt` on-device strip, zero background network) and the ad-hoc Gatekeeper step upfront so technical users trust the app immediately.
4. **Protect real-world privacy in every demo asset.** Every captured frame or clip ships cleanly masked without looking crudely censored.
