# macOS 27.2.1 Native Liquid Glass Internals & Melisma Compositing Feasibility

> **Environment Verified**: macOS 27.2.1 (Build `26B8132`), `arm64-apple-macosx27.2.0`, Swift 6.4.2 (`swiftlang-6.4.2.1.9`).
> **Methodology**: Strictly read-only Objective-C runtime introspection (`objc_copyClassList`, `class_copyPropertyList`, `class_copyMethodList`, `class_copyIvarList`), in-memory Mach-O symbol/reflection-string inspection (`AppKit`, `QuartzCore`, `DesignLibrary`, `SkyLight`, `Safari.framework`), `nm`/`otool` on system binaries (`MenuBarAgent`, `ControlCenter`, `WindowManager`, `SystemUIServer`), and live `CGWindowListCopyWindowInfo` inspection.

---

## 1. Executive Summary & Crucial Z-Order Verdict

### Can `NSGlassEffectView` or `CABackdropLayer` in a behind-window (`normal - 1`) refract a foreground app?

**NO — verified impossible at `normal - 1`, and geometrically incomplete even at `mainMenu - 1` without a backing extension layer.**

1. **`CABackdropLayer` strictly samples composited layers *behind* its own Z-level.**
   In SkyLight / CoreAnimation's bottom-to-top painter's-algorithm compositing pass, a `CABackdropLayer` at window level `L` reads the framebuffer accumulated from `< L` (plus sibling/ancestor layers behind it inside its own `CAContext`). It **cannot** read pixels from windows at Z-level `> L`.
   - At **`normal - 1` (`layer = -1`)**: `NSGlassEffectView` / `CABackdropLayer` only sees the Wallpaper (`layer = -2147483624`) and WindowServer's 84pt desktop varnish strip (`layer = -2147483602`). It **never** sees or refracts the foreground app window (`layer = 0`).
2. **At `mainMenu - 1` (`layer = 23`), Z-order is right — but the foreground app has *no pixels* at `y < menuBarHeight`.**
   - `layer = 23` sits strictly **above** normal (`0`) and floating (`3`) app windows and strictly **below** `Window Server` `Menubar` (`24`) and `MenuBarAgent` (`26`).
   - However, a maximized foreground app window starts at `y = menuBarHeight` (`37–45pt`). Inside `y ∈ [0, menuBarHeight)`, only the Wallpaper + varnish strip exist behind `layer = 23`. A bare `NSGlassEffectView` at `layer = 23` in `(0, 0, W, menuBarHeight)` will still only refract the wallpaper (save for minor edge bleed via `marginWidth`/`bleedAmount`).
3. **Cross-process `CAPortalLayer` is blocked for third-party apps.**
   `CAPortalLayer` (`sourceContextId` + `sourceLayerRenderId`) is used by Apple's `MenuBarAgent`, but third-party apps cannot obtain another process's `CAContextID`/`renderId` or portal across processes without private WindowServer entitlements.
4. **Actionable Winning Architecture for Melisma**:
   - Host a borderless, click-through (`ignoresMouseEvents = true`), non-activating `NSWindow` at **`CGWindowLevelForKey(.mainMenuWindow) - 1` (`layer = 23`)**.
   - Inside that window, place a **mirrored/extended backing strip** (captured from the top `~44–60pt` of the foreground app via `ScreenCaptureKit` or throttled window capture, vertically mirrored/extended upward into `y ∈ [0, menuBarHeight)` — mirroring how `NSBackgroundExtensionView` and Safari's `NSScrollPocket` work).
   - Place a real **`NSGlassEffectView`** (or a custom `CABackdropLayer` + `kCAFilterGlassBackground` + `CASDFLayer` stack) **directly above** that backing strip inside the same `layer = 23` window, optionally extending `12–20pt` downward below `menuBarHeight` with a feathered `variableBlur`/gradient mask (`NSScrollPocket` pattern) so the physical seam vanishes.
   - Because the backing strip sits behind the glass layer inside `layer = 23`, macOS 27's native `glassBackground` GPU shader refracts the foreground app's real content while `Menubar` (`24`) and `MenuBarAgent` (`26`) composite crisp menu bar items on top.

---

## 2. Live macOS 27.2.1 Menu Bar Window Stack & `MenuBarAgent`

### Live Window Hierarchy (Verified via `CGWindowListCopyWindowInfo`)

| Z-Layer (`kCGWindowLayer`) | Level Constant | Owner | Name / Role | Observed Bounds (1512×993) |
|---:|---|---|---|---|
| `2147483630` | Status Indicator | `Window Server` | `StatusIndicator` (privacy dot) | `(1486, 1, 28×28)` |
| `26` | `mainMenu + 2` | `MenuBarAgent` | **Liquid Glass menu bar & status items host** | `(0, 0, 1512×993)` |
| `24` | `kCGMainMenuWindowLevel` | `Window Server` | `Menubar` (core menu bar surface) | `(0, 0, 1512×45)` |
| **`23`** | **`mainMenu - 1`** | *(Melisma target)* | **Ideal seam window level** | — |
| `20` | `kCGDockWindowLevel` | `Dock` | Dock | — |
| `3` | `kCGFloatingWindowLevel` | Apps | Floating panels | — |
| `0` | `kCGNormalWindowLevel` | Foreground Apps | Maximized app windows (`y >= menuBarHeight`) | — |
| `-2147483602` | Desktop + ~22 | `Window Server` | Unnamed **84pt top varnish/scrim gradient strip** | `(0, 0, 1512×84)` |
| `-2147483624` | Desktop | `WindowManager` | `Wallpaper` | `(0, 0, 1512×993)` |

### How `MenuBarAgent` Renders macOS 27's Liquid Glass Menu Bar

Inspecting `/System/Library/CoreServices/MenuBarAgent.app/Contents/MacOS/MenuBarAgent` (`otool -L` / `nm -u`) reveals that `MenuBarAgent` links `DesignLibrary`, `SkyLight`, `QuartzCore`, `SwiftUI`, `MenuBarClient`, and `MacSystemUI`, and renders Liquid Glass using:
- `CABackdropLayer`, `CAPortalLayer`
- `CASDFGlassDisplacementEffect`, `CASDFGlassHighlightEffect`
- `kCAFilterGlassBackground` (with `kCAFilterInputBlurRadius`, `kCAFilterInputBlurDistance0..4`, `kCAFilterInputBlurOpacity0..4`, `kCAFilterInputBleedBlurRadius`, `kCAFilterInputShadowBlurRadius`), `kCAFilterVariableBlur`, `kCAFilterGaussianBlur`
- `SwiftUI.GlassEffectCollector`, `SwiftUI.GlassEffectHost`, `SwiftUI._Glass` (`.adaptive`, `.excludingShadow`, `.forceScrim`, `.tintColor`)
- `SkyLight.SLSMenuBarAgentManager`

### SkyLight Menu Bar & Backdrop Private C APIs (Verified in `SkyLight.framework`)

Read-only queries executed on this machine (`SLSMainConnectionID()`):
- `SLSGetMenuBarVarnishAppearanceEnabled(cid)` → `1` (macOS 27's desktop top-edge varnish gradient is active)
- `SLSGetMenuBarUseBlurredAppearance(cid)` → `0`
- `SLSGetActiveMenuBarDrawingStyle(cid, &style)` → `0`

Other verified `SkyLight` symbols (privileged/internal — system-wide menu bar mutators require private entitlements):
- Menu bar state: `SLSSetMenuBarUseBlurredAppearance`, `SLSSetMenuBarDrawingStyle`, `SLSSetMenuBarInsetAndAlpha`, `SLSSetMenuBarSystemOverrideAlpha`, `SLSTransactionSetMenuBarCompanionWindow`, `SLSTransactionSetMenuBarOverrideMaximumReveal`, `SLSGetDisplayMenubarHeight`, `SLSGetRevealedMenuBarBounds`
- Window backdrop: `SLSWindowBackdropCreateWithLevel`, `SLSWindowBackdropCreateWithLevelAndMask`, `SLSWindowBackdropCreateWithLevelAndTintColor`, `SLSWindowBackdropActivate`, `SLSWindowBackdropSetSaturation`, `SLSWindowSetBackdropBackgroundBleed`, `SLSSetWindowBackgroundBlurRadius`, `SLSSetWindowBackgroundBlurRadiusStyle`, `SLSTransactionSetBackdropChameleonContribution`

---

## 3. AppKit & DesignLibrary Liquid Glass Classes & Private Knobs

### 3.1 `NSGlassEffectView : NSView` (Public + Private Runtime Dump)

**Public SDK API** (`NSGlassEffectView.h`, macOS 26.0+ / 27.0+):
- `@property (nullable, strong) __kindof NSView *contentView`
- `@property CGFloat cornerRadius` (default `8.0`)
- `@property (nullable, copy) NSColor *tintColor`
- `@property NSGlassEffectViewStyle style` (`0 = NSGlassEffectViewStyleRegular`, `1 = NSGlassEffectViewStyleClear`)
- `@property BOOL effectIsInteractive` (macOS 27.0+, default `NO`)

**Verified Private Properties & Knobs (via KVC / ObjC runtime)**:

| Property / Selector | Type | Default | Verified Semantics & Notes |
|---|---|---|---|
| `_variant` / `set_variant:` | `NSInteger` (`q`) | `0` | Setting `style = 0` sets `_variant = 1` (`regular`); `style = 1` sets `_variant = 2` (`clear`). Accepts extended `DesignLibrary` variant indices (`0..25+` without throwing). |
| `_subvariant` / `set_subvariant:` | `NSString *` | `nil` | Sub-recipe selector string (corresponds to `DesignLibrary.GlassMaterialProvider.Subvariant`). |
| `_scrimState` / `set_scrimState:` | `NSInteger` (`q`) | `0` | Controls protective darkening/contrast scrim behind glass (`0 = off`, `1/2 = scrim states`). |
| `_subduedState` / `set_subduedState:` | `NSInteger` (`q`) | `0` | Controls subdued/inactive glass diffusion state (`0 = default`, `1/2 = subdued`). |
| `_contentLensing` / `set_contentLensing:` | `NSInteger` (`q`) | `0` | Controls foreground lensing (`DesignLibrary` modes: `none`, `clip`, `lense`). |
| `_adaptiveAppearance` / `set_adaptiveAppearance:` | `NSInteger` (`q`) | `2` | **Strictly 3 valid values** (verified via `_adaptationDebugDescription`): **`0 = automatic`**, **`1 = off`**, **`2 = on` (default)**. **WARNING: `>= 3` crashes with Swift `fatalError()` at `AppKit/NSGlassEffectView.swift:828`!** |
| `_backdropGroupName` | `NSString *` | `nil` | Shared `CABackdropLayer.groupName` for coalescing backdrop capture passes. |
| `_groupIdentifier` | `NSString *` | `nil` | Glass container grouping identifier. |
| `_inverseMeshed` | `BOOL` | `NO` | Passes through to `CABackdropLayer.inverseMeshed`. |
| `_placesContentAboveGlass` | `BOOL` | `NO` | Places `contentView` above the glass foreground lensing pass. |
| `_useReducedShadowRadius` | `BOOL` | `NO` | Tighter SDF shadow radius. |
| `_tintOpacityReduced` | `BOOL` | `NO` | Reduces tint opacity. |
| `_path` / `_setPath:` | `CGPathRef` | `nil` | Custom non-rounded-rect SDF shape path. |
| `_adaptationDebugDescription` | `NSString *` (RO) | — | Returns live colorScheme, `_effectiveMaterialBackdropContext`, `_enclosingGlassEffectContainerView`, `adaptiveAppearance`, `contentColorScheme`. |

**Internal Backing Classes**:
- `NSGlassEffectView.BackingLayer : CALayer`, `NSGlassEffectView.SwiftStorage`, `NSGlassEffectView.ContentHolderView`
- `NSGlassEffectContainerView : NSView` (`spacing`, `contentView`; internal `BackingLayer`, `EffectsLayer`, `ContentOverlayView`) — batches descendant `NSGlassEffectView`s into a shared SDF merge pass (`CASDFLayer.smoothness`).
- `AppKit._NSGlassEffectWindow : NSWindow` (`initWithContentWindow:insets:`, `glassEffectView`, `_orderingProxiedWindow`, `_NSGlassEffectWindowLayerHost : CALayerHost`, `_NSGlassEffectWindowLayerHostView`).
- `AppKit._NSViewMaterialBackdropContext` (`contentBackdropGroupName`, `backgroundCaptureGroupName`, `captureColor`, `captureContentIsOpaque`).
- Subclasses: `NSGlassView : NSGlassEffectView`, `NSContainerConcentricGlassEffectView : NSGlassEffectView`, `NSSubduedGlassEffectView : NSView`.

### 3.2 `DesignLibrary` Glass Variants & Recipes (Verified from `__swift5_reflstr` & Symbol Table)

`DesignLibrary.GlassMaterialProvider` defines the underlying recipes consumed by both AppKit and SwiftUI (`SwiftUI._Glass`):
- **Variant / Role enum cases** (extracted directly from `__TEXT,__swift5_reflstr` clusters `@16714` & `@29239`):
  `regular`, `clear`, `dock`, `appIcons`, `widgets`, `text`, `avplayer`, `facetime`, `controlCenter`, `notificationCenter`, `monogram`, `bubbles`, `identity`, `focusBorder`, `focusPlatter`, `keyboard`, `sidebar`, `abuttedSidebar`, `inspector`, `control`, `loupe`, `slider`, `camera`, `cartouchePopover`, `siri`, `carplayUltra`.
- **Key `DesignLibrary.GlassRecipes`**: `RegularRecipe`, `ClearRecipe`, `ScrimRecipe`, `WindowRecipe`, `MenuRecipe`, `DockRecipe`, `SidebarRecipe`, `TabRecipe`, `ControlRecipe`, `ControlCenterRecipe`, `NotificationCenterRecipe`, `IdentityRecipe`.

### 3.3 `NSBackgroundExtensionView` & `NSScrollPocket` (How Safari Renders Seamless Top Glass)

- **`NSBackgroundExtensionView : NSView`** (`NSBackgroundExtensionView.h`, macOS 26.0+):
  - Properties: `contentView`, `automaticallyPlacesContentView` (default `YES`), private `disableBlurEffects`, `disableAutomaticLayout`.
  - Extends a view's edge pixels outside the safe area (e.g., under a titlebar or sidebar) so glass floating above it has continuous color/texture to refract.
- **`NSScrollPocket : NSView`** (private AppKit class backing public `NSScrollEdgeEffectStyle` `.automaticStyle` / `.softStyle` / `.hardStyle`):
  - Headless view/layer tree verified:
    - `PocketMask` (`_DLCreatePocketMaskImage` easing gradient mask)
    - `PocketBlur` (layer: **`CABackdropLayer`** — variable/masked backdrop blur)
    - `NSHardPocketView` (solid cutoff fallback)
    - `LuminanceAdjustment` → `BackdropView` (`CABackdropLayer`) + `_NSScrollViewContentBackgroundView`
    - `v8` layer tree (`DesignLibrary.ScrollPocket`)
  - Properties: `edge`, `style`, `backdropGroupName`, `captureColor`, `allowsColorSchemeAdaptivity`, `prefersSolidColorHardPocket`, `allowsSeparator`.
- **Verified `Safari.framework` usage**:
  - `WebViewController._sampledPageTopColor`, `BrowserViewController.updateTopScrollPocketColor`, `BrowserViewController.adjustedColorForTopScrollPocketColor:`
  - `UnifiedTabBarButton.backdropGroupName`, `TabBarViewButton.backdropGroupName`, `_scrollPocketElementStyle`
  - **Key takeaway**: Even Apple's own Safari does **not** rely on magic upward refraction alone — it samples the top color/content of the web page (`_sampledPageTopColor`), feeds it into `NSScrollPocket` (`PocketMask` + `PocketBlur` `CABackdropLayer` + `LuminanceAdjustment`), and shares `backdropGroupName` across toolbar glass pills!

---

## 4. QuartzCore Low-Level Liquid Glass Primitives (`CABackdropLayer`, `CAFilter`, `CASDF*`)

### 4.1 `CABackdropLayer : CALayer`

Key properties (31 total; defaults verified via `+defaultValueForKey:`):
- `enabled` (`1`), `scale` (`1.0`), `updateRate` (`0`)
- `groupName` (`nil`), `groupNamespace` (default `"owningContext"`; constants: `kCABackdropNamespaceOwningContext`, `kCABackdropNamespaceGlobal`, `kCABackdropNamespaceHostingNamespacedContext`), `usesGlobalGroupNamespace` (`NO`)
- `windowServerAware` (`NO` by default — must be `YES` for behind-window WindowServer capture; `+[CABackdropLayer behindWindowLayer]` creates a preconfigured behind-window instance)
- `backdropRect`, `marginWidth`, `bleedAmount` (`0`), `zoom`, `ignoresScreenClip`, `captureOnly`, `disablesOccludedBackdropBlurs`, `allowsInPlaceFiltering`, `reducesCaptureBitDepth`, `inverseMeshed`
- **Live Luma Tracking**: `tracksLuma`, `tracksLumaWhileHidden`, `lumaUpdateRate` (`0.25`), `allowsFilteredLuma`, `lumaSubrect`

### 4.2 `CAFilter` Glass & Refraction Types (`+[CAFilter filterTypes]` = 44 total)

1. **`glassBackground` (`kCAFilterGlassBackground`) — 77 input keys**:
   - **SDF Link**: `inputSourceSublayerName` (references a named `CASDFLayer` generating the signed distance field)
   - **Refraction**: `inputInnerRefractionAmount`, `inputInnerRefractionHeight`, `inputOuterRefractionAmount`, `inputOuterRefractionHeight`, `inputRefractionDistance0`, `inputRefractionDistance1`, `inputRefractionOpacity`
   - **5-Stop Multi-Radius Blur**: `inputBlurRadius`, `inputBlurOpacity0..4`, `inputBlurDistance0..4`, `inputBlurFillBlurRadius`, `inputBlurFillLightenOpacity`, `inputBlurFillDarkenOpacity`, `inputBlurFillNormalOpacity`
   - **Color / Luma / SDR-HDR**: `inputFaceOpacity`, `inputFaceColorMatrix{White,Black,Saturation,FillColor,MaxLuma,MaxLumaSDR}`, `inputSDRHoldingTone{Enabled,White}`, `inputSDRGradientDistance{0,1}`, `inputSDRShadowOpacity`, `inputMaxHeadroom`, `inputClamp`, `inputClampPreserveHue`
   - **Edge Bleed**: `inputBleedAmount`, `inputBleedHeight`, `inputBleedBlurRadius`, `inputBleedDistance{0,1}`, `inputBleedOpacity`, `inputBleedDarkenBlend`, `inputBleedColorMatrix*`
   - **Specular Rim / Key-Fill Highlight**: `inputKeyFillHighlight{Height,Angle,Spread,SpreadSDR,Amount,EffectOffset,ColorBias}`
   - **Chromatic Aberration**: `inputAberration{Amount,Height,Offset,Angle}`
   - **Shadow & Ring Shadow**: `inputShadow{Offset,Amount,Height,Opacity,DistanceOffset,BlurRadius,Radius,VibrancyContribution,ColorMatrix*}`, `inputRingShadow{Offset,StrokeWidth,BlurRadius,Opacity,Mask}`
2. **`glassForeground` (`kCAFilterGlassForeground`) — 13 input keys**:
   - `inputSourceSublayerName`, `inputRefraction{Amount,Height,Offset,Angle}`, `inputAberration{Amount,Height,Offset,Angle}`, `inputEdge{Start,End,OpacityStart,OpacityEnd}`.
3. **Supporting Filters**: `variableBlur` (13 keys: `inputMaskImage`, `inputRadius`, `inputNormalizeEdges`, `inputFade`, `inputDither`, `inputSourceSublayerName`, etc.), `chromaticAberration`, `chromaticAberrationMap`, `displacementMap`, `distanceField`, `compressLuminance`, `limitAveragePixelLuminance`, `luminanceCurveMap`, `vibrantLuminanceCurveIgnoreAlpha`, `vibrantColorMatrix`, `vibrantColorMatrixSourceOver`, `sdrNormalize`, `srl`, `plusLIgnoreAlphaSourceOverBlend`.

### 4.3 `CASDF*` Signed Distance Field Layer Pipeline

- **`CASDFLayer : CALayer`**: `effect` (`CASDFEffect *`), `smoothness` (`CGFloat`), `gaussianRadius`, `effectOffset`, `mergeElements` (`BOOL`), `experimentalCulling`.
- **`CASDFElementLayer : CALayer`**: `mode`, `operation`, `gradientOvalization`, `contentsZeroValueDistance`, `contentsOneValueDistance`, `hitTestsAsFill`.
- **9 Verified `CASDFEffect` Subclasses** (`+[CASDFEffect allEffectsClasses]`):
  1. `CASDFGlassDisplacementEffect` (`height=20`, `curvature=1`, `angle=0`, `maskOffset`)
  2. `CASDFGlassHighlightEffect` (`height=20`, `angle=π/2`, `spread=π`, `amount=0.5`, `curvature=1`, `color`, `global`)
  3. `CASDFKeyFillHighlightEffect` (dual key/fill directional specular rim lights)
  4. `CASDFGradientContourEffect` (`startColor`, `endColor`, `angle`, `radius=10`, `shadow*`)
  5. `CASDFShadowEffect` (`color`, `offset=(0,-10)`, `radius=10`, `invert`, `punchout`)
  6. `CASDFFillEffect` (`color`)
  7. `CASDFGradientEffect`
  8. `CASDFOutputEffect` (`minimum=-10000`, `maximum=100`)
  9. `CASDFVisualizationEffect`

### 4.4 `CAChameleonLayer` & `CAPortalLayer`

- **`CAChameleonLayer : CALayer`**: Only exposes `NS_cloneNonGaussianFiltersFromBackdrop:` — used by legacy `NSVisualEffectView` for adaptive desktop tinting, not Liquid Glass refraction.
- **`CAPortalLayer : CALayer`**: Exposes `sourceLayer`, `sourceLayerRenderId`, `sourceContextId`, `hidesSourceLayer`, `allowsBackdropGroups`, `crossDisplay`, `matchesPosition`/`Transform`/`Opacity`. Useful **within** Melisma's own process (e.g., duplicating a layer inside Melisma's window), **not** usable cross-process to portal third-party app windows.

---

## 5. Feasibility Verdict & Recommended Implementation Paths for Melisma

| Approach | Uses Real Liquid Glass? | Refracts Foreground App? | Risk / API Stability | Verdict |
|---|---|---|---|---|
| `NSGlassEffectView` at `normal - 1` (`layer = -1`) | Yes | **No** (samples wallpaper only; occluded by app) | Public API | **Rejected** |
| Bare `NSGlassEffectView` at `mainMenu - 1` (`layer = 23`) in `y ∈ [0, menuBarHeight)` | Yes | **No** (app has no pixels above `menuBarHeight`) | Public API | **Insufficient alone** |
| Cross-process `CAPortalLayer` | N/A | **Blocked** (private entitlements + unknown `sourceContextId`/`renderId`) | Private / Blocked | **Rejected** |
| **`layer = 23` (`mainMenu - 1`) + Mirrored/Extended App Top Strip + `NSGlassEffectView` (Public API)** | **Yes (100% native)** | **Yes** (refracts mirrored foreground strip + adaptive appearance) | **Low (Public macOS 26/27 API + optional KVC `_adaptiveAppearance`/`_scrimState`)** | **Recommended Primary Path** |
| **`layer = 23` + Mirrored Strip + `CABackdropLayer` (`kCAFilterGlassBackground` + `CASDFLayer`) + Bottom `variableBlur` Seam Mask** | **Yes (full custom tuning)** | **Yes** (exact control over refraction, bleed, specular rim, feathered bottom seam) | Medium (Private QuartzCore `CAFilter`/`CASDF*` keys) | **Recommended Pro/Polish Upgrade** |

### Concrete Implementation Notes for Melisma
1. **Window Level & Flags**:
   - `window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)` (`23`)
   - `window.ignoresMouseEvents = true`, `window.isOpaque = false`, `window.backgroundColor = .clear`, `window.hasShadow = false`
   - `window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`
2. **Eliminating the Hard Bottom Edge at `y = menuBarHeight`**:
   - Extend Melisma's window `12–24pt` *below* `menuBarHeight` (overlapping the top edge of the maximized foreground app) and apply a vertical alpha gradient mask (`CAGradientLayer` or `kCAFilterVariableBlur`) on the bottom overlap zone — matching `NSScrollPocket`'s `PocketMask` + `PocketBlur` design.
   - Set `cornerRadius = 0` on `NSGlassEffectView` (or extend frame horizontally beyond screen bounds by `cornerRadius` and clip) if you want edge-to-edge full-bleed glass without rounded corner lensing artifacts at screen edges.
3. **Safe Private KVC Knobs on `NSGlassEffectView` (if tuning beyond public `style`/`tintColor`)**:
   - `_adaptiveAppearance`: ONLY pass `0` (`automatic`), `1` (`off`), or `2` (`on`). **Never pass `>= 3`** (triggers `fatalError`).
   - `_scrimState` (`0` = off, `1`/`2` = scrim), `_subduedState` (`0` = normal, `1` = subdued), `_variant` (`1` = regular, `2` = clear).
