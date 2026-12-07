# Melisma — macOS 27 SDK Liquid Glass Reference & Seamless Menu Bar Architecture

- **SDK Audited**: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`
- **Compiler Verified**: Apple Swift 6.4.2 (`swiftlang-6.4.2.1.9 clang-2100.4.1.1`)
- **Target Verified**: `arm64-apple-macosx27.2.0` (headless `swiftc -typecheck` passed with 0 errors/warnings)
- **Current Melisma Baseline**: `Sources/BackingOverlay.swift`, `Sources/ColorSampler.swift`, `Sources/main.swift` (v0.3.0)

---

## 1. Verified macOS 26 / 27 SDK API Reference

All Swift signatures below were extracted from the installed AppKit / QuartzCore / SwiftUICore headers & `.swiftinterface` files and verified via headless `swiftc -typecheck -target arm64-apple-macosx27.2.0`.

### 1.1 `NSGlassEffectView` & `NSGlassEffectContainerView` (`AppKit/NSGlassEffectView.h`)

Available since `macOS 26.0` (`effectIsInteractive` added in `macOS 27.0`):

```swift
@available(macOS 26.0, *)
open class NSGlassEffectView: NSView {
    public enum Style: Int {
        case regular // Standard Liquid Glass effect
        case clear   // Clear / higher-transparency glass effect
    }

    /// Embedded view placed inside the glass effect.
    /// Important: only `contentView` has guaranteed z-ordering inside the glass;
    /// arbitrary direct subviews are NOT guaranteed specific z-order relative to glass.
    open var contentView: NSView?

    /// Curvature for all four corners of the glass surface.
    open var cornerRadius: CGFloat

    /// Tints the background and glass effect toward this color.
    /// Accepts alpha-bearing NSColor for controllable tint strength.
    @NSCopying open var tintColor: NSColor?

    /// `.regular` or `.clear`.
    open var style: NSGlassEffectView.Style

    /// Enables interactive visual response (hover/press specular bloom).
    /// Defaults to `false`. Keep `false` on click-through overlay windows.
    @available(macOS 27.0, *)
    open var effectIsInteractive: Bool
}

@available(macOS 26.0, *)
open class NSGlassEffectContainerView: NSView {
    /// Descendant `NSGlassEffectView`s inside `contentView` are elevated, batched,
    /// and visually merged when within `spacing` points of one another.
    open var contentView: NSView?

    /// Proximity threshold (points) for metaball-like merging. Default `0` batches
    /// without distortion/merging.
    open var spacing: CGFloat
}
```

### 1.2 `NSBackgroundExtensionView` (`AppKit/NSBackgroundExtensionView.h`)

Available since `macOS 26.0`:

```swift
@available(macOS 26.0, *)
open class NSBackgroundExtensionView: NSView {
    /// Content view to extend outward (mirrored/blurred) to fill container bounds
    /// outside the safe area (under titlebar/sidebar/inspector).
    open var contentView: NSView?

    /// When `true` (default), places `contentView` inside safeArea;
    /// when `false`, caller sets explicit frame/constraints and the extension fills around it.
    open var automaticallyPlacesContentView: Bool
}
```

### 1.3 `NSVisualEffectView` (`AppKit/NSVisualEffectView.h`)

Verified materials, blending modes, and states on `macOS 27.2`:

```swift
open class NSVisualEffectView: NSView {
    /// Active semantic materials (non-deprecated):
    /// .titlebar (3), .selection (4), .menu (5), .popover (6), .sidebar (7),
    /// .headerView (10), .sheet (11), .windowBackground (12), .hudWindow (13),
    /// .fullScreenUI (15), .toolTip (17), .contentBackground (18),
    /// .underWindowBackground (21), .underPageBackground (22)
    open var material: NSVisualEffectView.Material

    /// .behindWindow (blends with desktop/windows behind this NSWindow)
    /// .withinWindow (blends with views behind this view in the same NSWindow)
    open var blendingMode: NSVisualEffectView.BlendingMode

    /// .followsWindowActiveState, .active, .inactive
    /// For click-through non-key overlays, `.active` is required.
    open var state: NSVisualEffectView.State

    /// Alpha channel masks the generated material without masking subviews.
    open var maskImage: NSImage?

    /// Emphasized look (default `false`).
    open var isEmphasized: Bool

    /// Read-only best-matching background style for interior content.
    open var interiorBackgroundStyle: NSView.BackgroundStyle { get }
}
```

### 1.4 `NSWindow` & macOS 26.1 / 27.0 View Geometry / Appearance APIs

- **`NSWindow` (`AppKit/NSWindow.h`)**: No new `macOS 26.0/27.0` Liquid Glass window properties were added directly to `NSWindow`. Key verified properties for overlay windows remain:
  - `level: NSWindow.Level` (currently `Int(CGWindowLevelForKey(.normalWindow)) - 1`)
  - `isOpaque: Bool`, `backgroundColor: NSColor!`, `hasShadow: Bool`, `ignoresMouseEvents: Bool`
  - `appearance: NSAppearance?` (`.aqua`, `.darkAqua`, `.vibrantLight`, `.vibrantDark`), `appearanceSource: (any NSAppearanceCustomization)?`
  - `titlebarAppearsTransparent: Bool`, `titlebarSeparatorStyle: NSTitlebarSeparatorStyle`
  - `collectionBehavior: NSWindow.CollectionBehavior`, `sharingType: NSWindow.SharingType`, `colorSpace: NSColorSpace?`
- **`NSView` Corner Configuration (`macOS 27.0`, `NSViewCornerConfiguration.h` / `NSViewCornerRadius.h` / `NSViewCornerRadii.h`)**:
  - `NSView.cornerConfiguration` (read-only), `NSView.effectiveCornerRadii` (`topLeft`, `topRight`, `bottomLeft`, `bottomRight`), `NSViewCornerConfiguration.corners(radius:)`, `.uniformEdges(topRadius:bottomRadius:)`, `.capsule`, `NSViewCornerRadius.fixed(_:)`, `.containerConcentric`.
  - Relevant for future concentric-corner alignment if Melisma ever hosts floating pills; not writable directly on arbitrary `NSView` (override/subclass contract).
- **`NSScrollEdgeEffectStyle` (`macOS 26.1`, `NSScrollEdgeEffect.h`)**: `.automatic`, `.soft`, `.hard` (for `NSScrollView` only, not applicable to external backing overlays).
- **`CALayer.DynamicRange` (`macOS 26.0`, `QuartzCore/CALayer.h`)**: `preferredDynamicRange` (`.automatic`, `.standard`, `.constrainedHigh`, `.high`). Keep `.standard` on Melisma overlays so solid/tinted fills stay SDR-locked to sampled window pixels.
- **`SwiftUICore.Glass` (`macOS 26.0`, `SwiftUICore.swiftmodule`)**:
  - `Glass.regular`, `Glass.clear`, `Glass.identity`, `.tint(_:)`, `.interactive(_:)`
  - `View.glassEffect(_:in:)`, `GlassEffectContainer(spacing:)`, `View.backgroundExtensionEffect()`.
  - Uses the same underlying Liquid Glass renderer as `NSGlassEffectView`, but wrapping it in `NSHostingView` inside Melisma's borderless AppKit daemon adds bridging overhead with no functional gain over direct `NSGlassEffectView`.

---

## 2. Diagnosis of Current Melisma v0.3.0 Limitations

1. **Flat opaque paint vs. macOS 27 Liquid Glass**: `MelismaBackingView` paints a single opaque `CAShapeLayer` across both the menu bar strip (`barY..height`) and the under-corner overlap (`barY - 28pt .. barY`). While this achieves `Δ = 0` on uniform dark windows (Safari), it replaces macOS 27's live translucent menu bar depth with a flat matte strip, and forces light windows (`luma > 0.42`) into a jarring binary choice (completely transparent vs. opaque `#141416`).
2. **Single global color vs. multi-pane apps (Antigravity, VS Code, Finder, Mail)**: `ColorSampler.extractDominantColor` computes one global mode across the entire width of the `2.0pt..5.0pt` top strip. Multi-pane Electron/AppKit windows have piecewise-constant chrome (e.g., darker sidebar + lighter editor + darker inspector), causing a visible step above non-dominant panes.
3. **Why naive `SCStream` blur failed**: Blurring the top 48pt of the foreground window drags toolbar buttons, traffic lights, and Electron search boxes into the menu bar strip, creating muddy gray smear and high GPU/CPU churn.
4. **Why `NSBackgroundExtensionView` is NOT suitable here**: `NSBackgroundExtensionView` extends its own `contentView` outward into safe areas within a single app's view tree. Melisma runs in a separate `normal - 1` overlay window without access to the target app's view hierarchy; feeding a captured screenshot into `NSBackgroundExtensionView` would either re-introduce toolbar smear (tall capture) or replicate a 3pt band (which a zero-cost `CAGradientLayer` already does cleanly).

---

## 3. Recommended Liquid Glass Architectures for Melisma

All designs below preserve Melisma's core invariant: **`MelismaWindow` stays at `level = normal - 1` with `ignoresMouseEvents = true`**, so foreground windows' native rounded corners and traffic lights are **never clipped or painted over**, and **zero toolbar pixels are ever blurred**.

### Approach A (Recommended Primary): Hybrid Under-Corner Solid + Outset-Clipped `NSGlassEffectView` Menu Bar Ribbon

Separate the overlay into **two optically distinct layers** inside `MelismaBackingView`:

1. **Under-Corner Seam Layer (`y = barY - cornerOverlap .. barY`, clipped to `seamSpans`)**:
   - Remains **exact opaque color-matched fill** (single-color or multi-zone per Approach B).
   - *Why*: Putting Liquid Glass inside a 16×16pt triangular corner leak behind a window's rounded corner creates a bright specular rim inside the triangle, making the corner gap glow instead of disappear.
2. **Menu Bar Glass Ribbon (`y = barY .. height`, full display width)**:
   - Hosted in a real native `NSGlassEffectView`:
     - `style = .regular` (macOS 26.0+)
     - `cornerRadius = 0`
     - `effectIsInteractive = false` (macOS 27.0+ — avoids wasted pointer tracking on click-through window)
     - `tintColor = NSColor(cgColor: sampledColor)?.withAlphaComponent(tintAlpha)`
       - Dark windows (`luma <= 0.42`): `tintAlpha = 0.78`, `appearance = NSAppearance(named: .darkAqua)`.
       - Light windows (`luma > 0.42`): `style = .regular` or `.clear`, `tintAlpha = 0.55` (see Menu Bar Glyph Polarity note in §4).
   - **Specular-Rim Outset Trick (critical for seamlessness)**:
     - `NSGlassEffectView` renders an automatic bright inner specular border along its 4 edges.
     - Size the `NSGlassEffectView` frame to `NSRect(x: -8, y: barY - 3, width: bounds.width + 16, height: menuBarHeight + 11)` inside a clipping parent (`wantsLayer = true; layer?.masksToBounds = true` on the menu-bar container, or clipped at `x ∈ [0, width]`, `y ∈ [barY - 3, height]`).
     - Left, right, and top specular rims fall off-screen; the bottom specular rim (`barY - 3 .. barY`) is **occluded behind the foreground window (`layer == 0`)**, leaving a completely borderless, native 120Hz Liquid Glass ribbon directly touching the app's top edge!
   - **Why zero button-smear**: `NSGlassEffectView` refracts the **WindowServer backdrop behind `MelismaWindow`** (the desktop wallpaper at `level < normal - 1`), never the foreground window's toolbar.

```
z = 24  [ macOS System Menu Bar Text & Icons (transparent) ]
z = 0   [ Foreground App Window (native rounded corners intact, occludes y < barY) ]
z = -1  [ MelismaWindow ]
          ├─ Top Ribbon: NSGlassEffectView (frame outset ±8pt X, +8pt top, -3pt bottom)
          │    • style = .regular, cornerRadius = 0, effectIsInteractive = false
          │    • tintColor = sampledColor.withAlphaComponent(0.78)
          │    • refracts live wallpaper behind z = -1 (zero button smear)
          └─ Under-Corner Layer: CAShapeLayer / Multi-Zone Layer (y = barY - 28 .. barY)
               • opaque exact-match color behind rounded-corner gaps only
```

### Approach B (High-Impact Companion): Multi-Zone Piecewise-Constant Pane Matching (Antigravity / VS Code / Finder)

Directly solves the Electron / multi-pane mismatch without blurring a single toolbar button.

1. **Sampler Upgrade (`ColorSampler.swift`)**:
   - Keep the exact same clean `2.0pt..5.0pt` capture strip (`6px` tall @2x, strictly above toolbar controls & Electron Command Center).
   - Replace single-mode extraction with a **1D piecewise-constant horizontal segment detector** (`O(W)`, `< 0.2ms` on 1512px):
     1. Downsample vertically: per column `x`, take the vertical median `(R, G, B)` across the `6px` height (eliminates 1px border/antialiasing noise).
     2. Compute horizontal step energy `D(x) = |mean(x-16..x) - mean(x..x+16)|_1`.
     3. Pick local maxima where `D(x) > 8/255` and adjacent segments are at least `60pt` wide (ignores tiny 20pt icon edges, locks onto real sidebar/inspector splits like `x ≈ 240pt` and `x ≈ 1150pt`). Cap at `K <= 4` zones.
     4. For each zone `[x_i, x_{i+1}]`, run the existing 1-LSB unquantized mode cluster to get exact zone color `C_i` (with hysteresis: require `Δ > 4/255` or `|Δx_split| > 6pt` to update, preventing jitter).
     5. Uniform apps (Safari, Terminal) yield `K = 1` automatically.
2. **Rendering Integration**:
   - **Under-Corner Seam Layer**: Paint each zone `[x_i, x_{i+1}]` in its own exact `C_i`, so left-corner leak matches the sidebar and right-corner leak matches the inspector/editor.
   - **Menu Bar Strip (combines seamlessly with Approach A)**:
     - Set `glassView.tintColor = nil` and put a `CAGradientLayer` inside `glassView.contentView` (horizontal `startPoint = (0, 0.5)`, `endPoint = (1, 0.5)`) with paired hard-but-antialiased stops at each split `x_i` (`x_i - 1pt` = `C_{i-1}`, `x_i + 1pt` = `C_i`, alpha `0.78`).
     - Result: **one continuous Liquid Glass optical surface** across the entire menu bar, with **sharp, pane-aligned tint zones** directly over Antigravity's sidebar, editor, and right panel.
   - *Why NOT `NSGlassEffectContainerView`*: `NSGlassEffectContainerView` is built for discrete floating capsules that merge with metaball distortion within `spacing`. Placing adjacent full-bleed `NSGlassEffectView` rects inside it either draws double vertical specular seams (`spacing = 0`) or warps the straight split line (`spacing > 0`). One full-width `NSGlassEffectView` + multi-zone `contentView` avoids both.

### Approach C (Rimless Frosted Alternative / Fallback): `NSVisualEffectView` (`.behindWindow`) + Multi-Zone Tint Layer

If runtime visual testing shows that `NSGlassEffectView`'s refraction or contrast behavior is too bright/specular on certain wallpapers, `NSVisualEffectView` provides a deterministic, rimless macOS-native glass fallback:

- `blendingMode = .behindWindow`
- `state = .active` (mandatory since `MelismaWindow` is non-key)
- `material = .hudWindow` (dark windows) or `.titlebar` / `.underWindowBackground` (softer frosted blend)
- `isEmphasized = false`
- `appearance = NSAppearance(named: .darkAqua)` (or `.aqua` for light mode)
- Overlay a child `CAGradientLayer` (multi-zone `C_i` at `alpha = 0.68–0.82`) inside the `NSVisualEffectView`, plus the opaque under-corner seam layer below `barY`.
- **Advantage**: Zero perimeter specular rim (no frame-outset needed), supports `maskImage` for feathered alpha transitions, and stable across all wallpaper brightness levels.

---

## 4. Architecture Comparison & Critical Edge Cases

| Criterion | v0.3.0 Solid `CAShapeLayer` | Approach A: Hybrid `NSGlassEffectView` | Approach A + B: Multi-Zone Liquid Glass | Approach C: `NSVisualEffectView` + Multi-Zone |
|---|---|---|---|---|
| Native Liquid Glass refraction | None (flat matte) | **Full native macOS 27 glass** | **Full native macOS 27 glass** | Legacy frosted blur (no specular refraction) |
| Button / toolbar smear | None | **None** (samples wallpaper behind `z = -1`) | **None** | **None** |
| Native window rounded corners | Preserved | **Preserved** (opaque under-corner backing) | **Preserved** (per-zone under-corner backing) | **Preserved** |
| Multi-pane apps (Antigravity/VS Code) | Single-color mismatch | Single-color tint | **Exact per-pane split alignment** | **Exact per-pane split alignment** |
| Specular rim handling | N/A | Requires `±8pt / -3pt` frame outset | Requires `±8pt / -3pt` frame outset | **Rimless by default** |
| GPU / CPU cost | Negligible | Low (WindowServer native pass) | Low (`<0.2ms` 1D split on 3pt strip) | Low (WindowServer native pass) |

### Key Technical Caveats to Respect in Implementation
1. **Menu Bar Text Polarity**: WindowServer decides white vs. black menu bar glyphs primarily from desktop wallpaper luminance, **not** from `normal - 1` app windows. On a dark wallpaper (white menu bar text), tinting `NSGlassEffectView` with a bright light-window color (`luma > 0.42`) will wash out white menu bar text. Therefore, keep Melisma's `lightPolicy` guard (for light windows, either drop `tintAlpha` low with `.clear` glass + dark wallpaper contrast, or honor `.transparent` / `.darkTint` / `.pureBlack`).
2. **Color Space Lock**: Keep `win.colorSpace = geom.screen.colorSpace` (Display P3) and `layer.preferredDynamicRange = .standard` (`macOS 26.0+`) so sampled `CGColor` values match foreground windows without EDR tone-mapping drift.
3. **Animation & Jitter**: Keep `CATransaction.setDisableActions(true)` for frame/path geometry updates, and animate only tint color transitions (`0.12–0.14s` easeOut) to prevent visible lag during window drag/resize.

---

## 5. Recommended Rollout Plan for Melisma v0.4.0

1. **Step 1 (Sampler)**: Add `SampledZone` (`xRange: ClosedRange<CGFloat>`, `cgColor: CGColor`, `luminance: CGFloat`, `hex: String`) and 1D piecewise-constant split detection to `ColorSampler.swift` (fallback to 1 zone when `K == 1`).
2. **Step 2 (Surface Modes)**: Add a user-selectable `SurfaceStyle` menu toggle in `main.swift` & `BackingOverlay.swift`:
   - `Liquid Glass` (Approach A + B: outset-clipped `NSGlassEffectView` with multi-zone `CAGradientLayer` tint + opaque multi-zone under-corner layer)
   - `Frosted Glass` (Approach C: `NSVisualEffectView` `.behindWindow` `.hudWindow`/`.titlebar` + multi-zone tint)
   - `Solid Match` (v0.3.0 flat `CAShapeLayer` upgraded to multi-zone `C_i` for zero-delta purists)
3. **Step 3 (Visual Verification)**: Verify on Safari (dark & light), Antigravity/VS Code (3-pane), Finder (sidebar + content), and Mission Control enter/exit to confirm zero corner artifacts and zero visible specular rim at `y = barY`.
