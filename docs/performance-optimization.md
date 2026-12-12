# Melisma — Idle CPU & Capture Pipeline Optimization

- **Date**: 2026-12-10
- **Environment**: macOS 27.2.1 (`26B8132`), Apple Silicon (`arm64`, 15-core M5 Pro, 24 GB unified memory)
- **Scope**: `Sources/main.swift`, `Sources/ColorSampler.swift`, `build.sh` (`v1.1.0`, fixing the `v1.0.0` baseline idle CPU regression on the default `scrollBurst` engine)
- **Methodology**: Live process telemetry (`ps`, `top`, `pmset`, `ioreg`) and 1 ms call-stack sampling (`/usr/bin/sample`) before and after patching, including post-popover-close verification.

---

## 1. Executive Summary

During a live system performance audit, Melisma (`v1.0.0` baseline) was the #1 user-space CPU consumer, averaging **20–28% CPU** continuously at idle and accumulating **501 minutes (8h 21m)** of CPU time over ~3 days of uptime while keeping system daemons (`WindowServer`, `tccd`, `replayd`, `ControlCenter`, `MenuBarAgent`) persistently awake.

Profiling isolated **three concrete root causes**:
1. **Unconditional `@Published` writes at 12.5 Hz** triggering full SwiftUI / Liquid Glass layout and `MaterialEffectResolvedData` recomputation inside the **hidden** `NSPopover`.
2. **Unthrottled 0.08 s (12.5 Hz) fixed polling** calling `CGWindowListCopyWindowInfo` and uncached `NSRunningApplication(processIdentifier:)` lookups continuously, even when the desktop was completely static or Melisma was paused.
3. **Continuous ~2 Hz idle `SCScreenshotManager.captureImage` calls** (`0.85 s` canvas anchor + `1.2 s` top strip), waking `replayd`, `tccd`, `WindowServer`, and status-bar agents ~120 times per minute with zero user input.

After patching all three paths (while preserving instant burst responsiveness on scroll, click, window switch, resize, and Mission Control), Melisma's idle CPU dropped from **20–28% to 0.4%** (~98% reduction), hidden SwiftUI / Liquid Glass popover recomputation dropped to **0 samples**, and idle `replayd` / `ControlCenter` usage dropped to **0.0% / 0.1%**.

---

## 2. Symptoms & Pre-Patch Profiling Evidence

### Live System Snapshot (Before Patch)

- **Melisma process**: `20.8–28.0%` live CPU, `501:39` cumulative CPU over `2d 23h` elapsed.
- **Cascading system daemon load** over `4d 5h` uptime:
  - `WindowServer`: `42–50%` live CPU (`1279 min` cumulative)
  - `tccd`: `2.2–3.4%` live CPU (`139 min` cumulative)
  - `MenuBarAgent`: `121 min` cumulative
  - `ControlCenter`: `1.8–3.1%` live CPU (`115 min` cumulative)
  - `replayd`: `1.2–1.7%` live CPU (`82 min` cumulative)
  - `launchservicesd` / `runningboardd`: `24 min` / `20 min` cumulative

### Call-Stack Sampling (`/usr/bin/sample`, 2 s @ 1 ms)

1. **Main-thread SwiftUI / Liquid Glass recomputation while popover was closed**:
   - Top of stack dominated by `SwiftUICore`, `AG::Graph::UpdateStack::update()`, `AG::Subgraph::update()`, `AGGraphSetOutputValue`, and `MaterialEffectResolvedData.updateValue()` (`DesignLibrary`).
   - Trace path: `AppController.startPollTimerIfNeeded()` → `AppController.refreshAllDisplays(forceSample:)` → `PopoverViewModel.liveSubtitle.setter` → `NSHostingView.layout()` → `ControlPopoverView.body` (`GlassEffectContainer` + `.glassEffect(...)`).
2. **Timer work dominated by window inspection**:
   - 41 of 45 samples inside `startPollTimerIfNeeded()` were spent inside `WindowInspector.snapshot(on:)` (`CGWindowListCopyWindowInfo` + per-tick `NSRunningApplication(processIdentifier:)` resolution).

---

## 3. Root Causes

### 3.1 Hidden Popover Re-Render Storm (`Sources/main.swift`)

- `setupPopover()` attached `NSHostingController(rootView: ControlPopoverView(model: popoverModel))` to `NSPopover` at launch.
- `refreshAllDisplays(forceSample: false)` ran every `0.08 s` and unconditionally called `updateLiveReadout(...)` at the end of every tick (including in `.paused` mode).
- `updateLiveReadout` unconditionally assigned all three `@Published` properties (`liveSubtitle`, `liveSwatchColor`, `isTransparentSwatch`) without checking whether the popover was visible or whether values had changed.
- In SwiftUI / Combine, assigning an identical value to `@Published` still emits `objectWillChange.send()`. Once the popover had been opened at least once, its backing `NSHostingView` remained subscribed and re-evaluated the entire macOS 26/27 Liquid Glass view hierarchy (`GlassEffectContainer`, cards, capsules, six sliders) **12.5 times per second** while hidden.

### 3.2 Fixed 12.5 Hz Window Polling & Uncached PID Lookup (`Sources/main.swift`, `Sources/ColorSampler.swift`)

- `pollTimer` ran permanently at `0.08 s` with no `tolerance` (defeating macOS timer coalescing) and remained active even when `fillMode == .paused`.
- `WindowInspector.snapshot(on:)` instantiated a local `pidBundleCache: [pid_t: String]` on every invocation and discarded it immediately, forcing repeated `NSRunningApplication(processIdentifier:)` IPC queries for every floating system window (`layer >= 21`) 12.5 times per second.

### 3.3 Continuous Idle Screen Captures (`Sources/main.swift`)

Even on a completely static desktop with `syncEngine == .scrollBurst`:
- `scheduleCanvasAnchorRefreshIfNeeded` fired `SCScreenshotManager.captureImage` every **`0.85 s`** (`1.5 s` in Low Power Mode) whenever `tuning.canvasAnchor > 0.001` (default `0.20`).
- `refreshAllDisplays` fired a second `SCScreenshotManager.captureImage` for the top strip every **`1.2 s`** (`2.0 s` in Low Power Mode).
- Combined idle capture rate was `1/0.85 + 1/1.2 ≈ 2.01 captures/sec` (~121/min), continuously engaging `replayd`, `tccd` permission checks, GPU compositing in `WindowServer`, and status-bar/Control Center capture state updates.

### 3.4 Local Dev Signing Identity Mismatch (`build.sh`)

- `build.sh` searched only for `Apple Development`, `Developer ID Application`, or `Melisma Dev`, falling back to ad-hoc signing (`-`). Local development machines using another self-signed codesigning identity fell back to ad-hoc signing, invalidating the macOS Screen Recording TCC grant on rebuild.

---

## 4. Patch Summary

### 4.1 Popover Visibility Guard & Value Diffing (`Sources/main.swift`)

- Added internal shadow state (`activeSummary`, `activeSwatchColor`, `activeSwatchColorKey`, `activeSwatchIsTransparent`, `publishedSwatchColorKey`) on `AppController`.
- Updated `updateLiveReadout(...)` to always update the shadow fields, then return early unless `controlPopover?.isShown == true`. When visible, each `@Published` property is assigned only if its value (or quantized color key) actually changed.
- Updated `syncPopoverModelState()` (invoked on `togglePopover` / `popoverWillShow`) to diff-guard every `popoverModel` assignment and synchronize the latest swatch color and transparency state immediately upon opening.

### 4.2 Adaptive Poll Timer & `.paused` Shutdown (`Sources/main.swift`)

| State | Before | After | Timer `tolerance` |
| :--- | :--- | :--- | :--- |
| Active (within 2.5 s of launch, wake, click/drag start, scroll, app/space/theme/screen change, window move/resize, Mission Control, burst, knob preview) | `0.08 s` | `0.10 s` | `0.015 s` |
| Idle (Normal) | `0.08 s` | `0.50 s` | `0.10 s` |
| Idle (Low Power Mode) | `0.08 s` | `0.80 s` | `0.15 s` |
| `fillMode == .paused` | `0.08 s` | **Stopped** | — |

- Added `.leftMouseDown` to `NSEvent.addGlobalMonitorForEvents` solely to call `extendFastPoll(for: 2.5)` so window drags and resizes are picked up immediately at 10 Hz without triggering an unnecessary 30 fps screenshot burst until `.scrollWheel` or `.leftMouseUp`.
- Added `extendFastPoll` hooks to launch, wake/resume, workspace/space/theme/screen changes, Mission Control, window/bounds changes, and `resetToDefaults()`.

### 4.3 Process-Wide PID → Bundle ID Cache (`Sources/ColorSampler.swift`)

- Replaced the per-call dictionary in `WindowInspector.snapshot(on:)` with an `OSAllocatedUnfairLock`-guarded static cache (`60 s` TTL, bounded at `256` entries) to eliminate redundant `NSRunningApplication(processIdentifier:)` IPC on every poll tick.

### 4.4 Progressive Idle Capture Backoff (`Sources/main.swift`)

Active burst behavior (`33 ms` → `250 ms` via `BurstBackoff`) and immediate triggers (`forceSample`, window switch, bounds change, scroll/click) are unchanged. Only static-screen idle intervals were backed off:

| Capture Path | Before (Idle) | After (Burst / Transition) | After (Static Idle) |
| :--- | :--- | :--- | :--- |
| Canvas Anchor (`sampleCanvasAnchor`) | `0.85 s` (`1.5 s` LPM) | `1.0 s` (`2.0 s` LPM) | **`8.0 s`** (`12.0 s` LPM) |
| Top Strip (`sampleCompositedTopAppearance`) | `1.2 s` (`2.0 s` LPM) | `33 ms → 250 ms` | **`1.5 s → 3.0 s → 6.0 s`** (`2.5 s → 5.0 s → 10.0 s` LPM, keyed on `unchangedBurstCount`) |

This reduces steady-state idle `SCScreenshotManager.captureImage` calls from **~2.01/sec (~121/min)** to **~0.29/sec (~17/min)** — an **85% reduction** in idle ScreenCaptureKit invocations.

### 4.5 Build Script Signing Override (`build.sh`)

- Added support for the `SIGN_IDENTITY` environment variable override alongside the automatic `Apple Development`, `Developer ID Application`, and `Melisma Dev` lookup, allowing local development builds to preserve existing macOS Screen Recording TCC grants without hardcoding machine-specific signing identities.

---

## 5. Verification & Post-Patch Measurements

Built and signed cleanly via `./build.sh` (`swiftc -O`, 0 errors / 0 warnings, `codesign --verify --deep --strict` passed).

| Metric | Before Patch | After Patch |
| :--- | :--- | :--- |
| Melisma idle CPU | **20–28%** continuous | **0.4%** (`0:00.38` over 14 s) |
| Melisma active scroll / crossfade CPU | *(not separately isolated; idle baseline already 20–28%)* | **3.8–5.0%** (converges back to idle once `CADisplayLink` stops) |
| Hidden popover SwiftUI / `MaterialEffectResolvedData` samples | #1 hotspot in 2 s sample | **0 samples** (verified after opening & closing popover) |
| `replayd` idle CPU | 1.2–1.7% | **0.0%** |
| `ControlCenter` idle CPU | 1.8–3.1% | **0.1%** |
| Functional capture verification (`/tmp/melisma_state.txt`, DEBUG build) | Active | Confirmed live P3 64-stop sampling (`polarity=흰 글씨`, `#0F0F12`, `anchor=20%`) |

> **Measurement Note on `WindowServer`**: During post-patch sampling inside an active IDE session, `WindowServer` still reflected foreground GPU/Renderer activity from the IDE itself (`~32%` combined GPU + Renderer while streaming UI updates). Under Melisma's own 2 s sample after closing the popover, zero popover/SwiftUI/Liquid Glass frames remained on the main thread.

---

## 6. Operational Notes

- **Bundle ID & TCC consistency**: Official repository builds use `app.melisma.Melisma` in `Info.plist`. For local `./build.sh` rebuilds, pass `SIGN_IDENTITY="<your-signing-identity>"` (or use an `Apple Development`, `Developer ID Application`, or `Melisma Dev` certificate) so macOS preserves your existing Screen Recording TCC grant across rebuilds.
- **Primary files modified**:
  - `Sources/ColorSampler.swift` — bounded process-wide PID-to-bundle-ID cache
  - `Sources/main.swift` — popover visibility/diff guards, adaptive poll timer, `.paused` shutdown, and progressive idle capture backoff
  - `build.sh` — `SIGN_IDENTITY` environment variable override support alongside standard codesigning lookup

---

## 7. v1.2.0 Follow-Up: System Daemon Cascade Elimination & Metal OKLab Engine (2026-12-12)

### 7.1 Post-v1.1.0 Finding: Secondary macOS Daemon Cascade

Follow-up live telemetry on macOS 27.2.1 (`26B8132`, M5 Pro) revealed that even with `Melisma` itself at ~4% CPU, single-shot `SCScreenshotManager.captureImage` was still firing at **13–18 calls/sec** during active use and spurious idle-burst feedback loops (`363,896` approvals over 39 h in `ScreenCaptureApprovals.plist`). Each `SCScreenshotManager` call incurs ~28.2 ms IPC latency plus ~32 ms of cascading CPU across six system daemons (`tccd` code-signature re-verification, `replayd` session + plist writes, `ControlCenter` activity attribution + `opendirectoryd` queries, `MenuBarAgent` update-source resets, and `systemstatusd`).

### 7.2 v1.2.0 Architectural Changes

1. **Event-Driven Zero-Idle Capture & Unified Single-Shot Pipeline** (`Sources/ColorSampler.swift`, `Sources/main.swift`, `Sources/ControlPopover.swift`):
   - Eliminated periodic idle `SCScreenshotManager` polling and self-sustaining 30 fps burst loops (0 captures/sec at idle in Smart Burst, preserving zero macOS screen-recording indicator).
   - Unified menu-bar wallpaper luminance, dominant `CanvasColorAnchor`, and the 64-stop top edge into a single aspect-matched `SCScreenshotManager.captureSampleBuffer` call locking the 32BGRA `CVPixelBuffer` directly (zero `CGImage` / `CGContext.draw` copy, automatic `captureImage` fallback).
   - Added Z-order horizontal occlusion filtering (`VisibleWindowSegment`) so hidden stacked fullscreen windows never bleed cached colors or anchors into the frontmost app, plus `kCGWindowName` title-change triggers for instant keyboard tab switches and static-titlebar scroll cooldowns.
   - Added continuous `solidStrength (0..1)` Uniform Solid Top-Bar Lock eliminating wallpaper light bleed (`opacity = 1.0`, `seamRaw = 0.0`) on solid dark/light chrome while seamlessly blending into the 64-stop contour on scrolling colorful content.
   - Shared one `CGWindowListCopyWindowInfo` call per poll tick across all displays, added `attemptedPIDs` 30 s TTL on `SCContentFilter` cache, and set `MelismaWindow.sharingType = .none`.
2. **Single-Pass Metal OKLab Critically-Damped Spring Overlay** (`Sources/BackingOverlay.swift`, `build.sh`, `scripts/release.sh`):
   - Replaced the 7-layer CoreAnimation top-strip hierarchy (3× `CAGradientLayer`, 4× mask layers, and 128 `CGColor` allocations/tick = `7,680/s` at 60 Hz) with one SDR-locked Display P3 `CAMetalLayer` + runtime-compiled MSL fragment shader (zero `xcrun metal` / Xcode build dependency, `-framework Metal` only).
   - Replaced 1st-order RGB EMA with an analytical critically-damped 2nd-order spring (`ζ = 1.0`, `C¹` velocity continuity, zero overshoot) in Display-P3 OKLab (`2.38e-7` round-trip accuracy) + 1-LSB triangular IGN dithering, driven by on-demand `CAMetalDisplayLink` (`60 Hz` normal / `30 Hz` LPM to protect ProMotion panel power; auto-stops to `0%` on convergence).
3. **Zero-`CGColor` Swift Analysis & 24 fps Opt-In `SCStream`** (`Sources/ColorSampler.swift`, `Sources/LiveColorStream.swift`, `Sources/main.swift`):
   - Converted `SampledAppearance` to pure value-type `Sendable` (`SIMD3<Float>`, 0 `CGColor` allocations during sampling; swatch `CGColor` allocated lazily only when `controlPopover?.isShown == true`) with actor/queue-isolated reusable `AnalysisScratch` buffers.
   - Tuned opt-in `LiveColorStream` (`realtimeStream`) to `24 fps` normal / `15 fps` LPM with `SCFrameStatus != .complete` filtering and `0.29 µs` FNV-1a static-strip skip (`tccd 0.0%`, `replayd 0.2%`, clearly disclosing the macOS purple indicator).

### 7.3 v1.2.0 Live Verification (M5 Pro / macOS 27.2.1)

| Metric | `v1.1.0` (`scrollBurst` baseline) | **`v1.2.0` (`scrollBurst`)** | **`v1.2.0` (`realtimeStream` 24fps)** |
| :--- | ---: | ---: | ---: |
| Idle capture delta (`ScreenCaptureApprovals`) | `+105` / 8 s (`13.1/s`) | **`+0` / 12.9 s (`0.00/s`)** | **`+0` / 17.3 s (`0.00/s`)** |
| `Melisma` idle CPU | `4.0%` | **`0.08–0.1%`** | `1.79%` |
| `tccd` / `replayd` / `MenuBarAgent` / `ControlCenter` | `12.8% / 7.6% / 5.5% / 9.5%` (`35.4%`) | **`0.0% / 0.0% / 0.0% / 0.1%` (`0.1%`)** | **`0.0% / 0.2% / 0.0% / 0.1%` (`0.3%`)** |
| `Melisma` RSS memory | `114.9 MB` | **`73.9 MB` (-35.7%)** | — |
| Top-strip layers & glide `CGColor` allocs | `7 CALayers` · `7,680/s` | **`1 CAMetalLayer` · `0/s`** | **`1 CAMetalLayer` · `0/s`** |
| `analyzePixelBuffer` (`512×16` 32BGRA) | `40.00 µs` | **`22.99 µs` (`1.74×` faster)** | **`22.99 µs`** |
| Release binary / DMG (`arm64`, `-O`, 0 deps) | `1.5 MB` / `1.7 MB` | **`1.6 MB` / `1.7 MB`** | — |
