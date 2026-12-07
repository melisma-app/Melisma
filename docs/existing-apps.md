# Existing macOS 26 (Tahoe) & macOS 27 (Golden Gate) Menu Bar Apps and Liquid Glass Research

*Research compiled: 2026-12-03 | Context: Melisma*

---

## 1. Executive Summary

**Has any existing app or open-source project cracked seamless native Liquid Glass fusion between the macOS menu bar and active foreground app windows?**

**No.** Across commercial indie apps and open-source repositories on GitHub, **no product currently combines native Apple Liquid Glass (`NSGlassEffectView` / `CABackdropLayer`) with per-window active foreground matching and behind-corner (`normal - 1`) window fusion.** Existing tools split into two disconnected camps:

1. **Active-window color-matching overlays (`Dynamic Menu Bar`)**: Uses Screen Recording (`10–120 fps`) to sample vertical color bands from the top edge of the screen and paints a custom blurred/tinted strip + "seam cover" + corner rounding. However, it uses custom blur/color painting rather than true adaptive `NSGlassEffectView` foreground-pane fusion, and treats the bar as a screen-top overlay rather than a clean `normal - 1` backing surface tailored for sharp multi-pane toolbars and rounded window corners.
2. **Native `NSGlassEffectView` apps (`Thaw`, `LiquidBar`, `GlassBar`, `Bartender 7`, `Frost`)**: Use real `NSGlassEffectView` (including private `_variant` and `_backdropGroupName` keys and `CABackdropLayer` filter tuning), **but none of them sample or fuse with the active foreground app window**. They either style the menu bar against the *desktop wallpaper* (`Thaw`, `GlassBar`), replace the native menu bar outright (`LiquidBar`), or apply Liquid Glass only to a dropdown/overflow popover (`Frost`, `Bartender 7`).

Meanwhile, **macOS 27 ("Golden Gate", released September 14, 2026)** fundamentally broke legacy menu bar utilities by unifying the menu bar into a single window and removing the legacy desktop screenshot call—creating a fresh market reset on macOS 26/27.

---

## 2. Competitive & Open-Source Landscape

### Quick Comparison Matrix

| App / Project | Category | Pricing / License | macOS 26 / 27 Status | Rendering Mechanism | Matches Active Window? | Uses Real `NSGlassEffectView`? | URL |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Dynamic Menu Bar** | Live appearance overlay | $6.99 (1 Mac) / $9.99 (2) / $14.99 (5), 7-day trial | macOS 26 & 27 native | Screen-recorded live vertical color bands + custom blur/overlay + corner masks | **Yes** (10–120 fps pixel strip) | Pill glass fill / custom blur (not full-bar native window fusion) | https://dynamicmenubar.com/ |
| **Thaw** *(Ice fork)* | Icon manager + bar styler | Free / GPL-3.0 OSS | macOS 26 & **27.2** active | `NSPanel` at `statusWindow - 1` (`mainMenuWindow - 1` in fullscreen) + `NSGlassEffectView` + private `_variant` | **No** (wallpaper palette / solid / gradient only) | **Yes** (`_variant` `0...21`, icon shade matching) | https://github.com/thaw-app/Thaw |
| **LiquidBar** | Full menu bar replacement | Free / OSS | macOS 26+ | Hides native bar; SwiftUI bar with `NSGlassEffectView` + `CABackdropLayer` blur scaling + `NSVisualEffectView` fallback | **No** (draws desktop strip behind glass) | **Yes** (`_variant` 11/19, `_backdropGroupName`, `glassBackground` filter tuning) | https://github.com/jbroma/liquid-bar |
| **GlassBar** | Experimental bar background | Free / OSS (binaries only in releases) | macOS 26 beta (stale June 2025) | `NSGlassEffectView()` bar overlay | **No** (Clear / Rainbow / Gradient) | **Yes** (basic `NSGlassEffectView()`) | https://github.com/bartreardon/GlassBar |
| **WandelBar** | Wallpaper-band styler | Free / GPL-3.0 OSS | macOS 14–27 | Renders blur/tint/texture band onto a **copy of the wallpaper** (`NSWorkspace.setDesktopImageURL`) | **No** (wallpaper only; fails on video/dynamic wallpapers) | **No** | https://github.com/alexiosus/WandelBar |
| **Boring Old Menu Bar** | Opaque bar + notch hider | $9.95 once, 14-day trial | macOS 13–27 (v1.32 for 27) | Renders opaque top band onto wallpaper file copy (v1.32 covers PROLED XDR Dynamic Island height) | **No** (wallpaper only) | **No** | https://www.publicspace.net/BoringOldMenuBar/index.html |
| **Black Menu Bar** | Solid black bar / notch hider | $0.99 (Mac App Store) | macOS 26 & 27 | Overlay bar without modifying wallpaper files | **No** (solid black only) | **No** | https://blackmenubar.app/ |
| **Bartender 7** | Icon manager + bar styler | Paid / trial / Pro | macOS 27 (Bartender 6 for 26) | Rebuilt for Golden Gate; Liquid Glass Bartender Bar + bar tints/pills/outlines | **No** (fixed/profile/Space themes) | **Partial** (Bartender Bar / styling) | https://www.macbartender.com/ |
| **Frost** | Liquid Glass icon manager | Free / MIT OSS | macOS 26 & 27 | Dropdown overflow panel (`FrostBarPanel` at `.statusBar`) | **No** (doesn't style top bar) | **Dropdown only** (`.glassEffect(.regular, in: shape)`) | https://github.com/frostbar/frost |
| **Ice** | Icon manager + bar styler | Free / GPL-3.0 OSS | macOS 14–26 (**broken on 27**) | `MenuBarOverlayPanel` at `.statusBar` capturing wallpaper window + tint/gradient | **No** (wallpaper only) | **No** (CGContext + wallpaper capture) | https://github.com/jordanbaird/Ice |
| **Brimlight** | Animated bar themes & 3D pets | Free + Pro (3-day trial) | macOS 14+ | Metal-rendered animated canvas, equalizers, 3D cursor-chasing pets (~1% Apple Silicon CPU) | **Partial** (music/time-of-day, not window UI) | **No** | https://getbrimlight.com/ |
| **Menu Bar Tint** | 3-section bar tint | Free | macOS 10.13–26+ | Draws translucent tint **over** the bar (3 independent sections + hover fade) | **No** (static colors) | **No** | https://manytricks.com/menubartint/ |
| **Lickable Menu Bar** | Retro macOS bar skins | Free | Modern macOS | Built on `ChouTiUI`; Glossy (Tiger), Matte (Mavericks), Flat (Catalina) skins | **No** (retro themes) | **No** | https://honghaoz.com/ |
| **TopNotch / Forehead** | Notch hider | Free | macOS 11–26 (**TopNotch broke on 27**) | Paints black strip onto wallpaper copy (TopNotch last updated 2023) | **No** | **No** | https://topnotch.app/ |
| **Alcove / NotchNook** | Dynamic Island notch utilities | Paid | macOS 14–27 | Interactive notch-anchored capsules (media, live activities, file shelf, custom HUDs) | **No** | Adopt Liquid Glass styling for their own capsules | https://tryalcove.com/ / https://lo.cafe/ |
| **Liquid Radius** | Window corner-radius fixer | $6.99 once | macOS Tahoe | Forces uniform window/sidebar corner radii across apps (**requires SIP disabled**) | N/A (modifies window radii) | N/A | https://liquidradius.com/ |
| **SaneBar** | Privacy-first icon manager | Free / OSS | macOS 26 (**sunsetted on 27**) | Legacy per-item hooks | **No** | **No** | https://sanebar.com/ |

---

## 3. Deep-Dive into Key Competitors & OSS Implementations

### 3.1 Dynamic Menu Bar (Closest Commercial Competitor)
* **URLs**: https://dynamicmenubar.com/ | https://dynamicmenubar.com/features/ | https://dynamicmenubar.com/compare/ | https://dynamicmenubar.com/release-notes/
* **Developer**: Ah Yasin (independent developer; Apple Silicon only, macOS 26 Tahoe & macOS 27 Golden Gate; v1.0.1 released Sept 23, 2026).
* **How it works**:
  * Places an overlay **beneath** the menu bar text and icons rather than editing the wallpaper (`"An overlay beneath the bar's text and icons"`).
  * **Live mode**: Uses Screen Recording permission to read pixels immediately below the menu bar at `10–120 fps` (`15 fps` default) and projects **vertical color bands** upward so tabs, split panes, and gradients align with the bar. Includes *"Pause sampling while the pointer is in the menu bar"* (so open menus don't taint the bar), *"Smooth colors"* temporal blending to damp flicker, and *"Render the overlay behind app windows instead of on top"*.
  * **Shape & Corner tooling**: Full Bar (with *"seam cover for the window's top edge"* and *"Overlay stroke"* hairline), Pill mode (two floating pills tracking app menus via Accessibility and status items; rebuilt on macOS 27), Screen Corners (rounds bottom/top display corners independently), and **Fill Window** (remaps the green traffic light to fill the screen without entering a separate macOS Full Screen Space).
  * **Extras**: 120 Hz music visualizer, playback progress bar along the top edge, cursor-tracking light beam, per-app profiles, excluded apps list.
* **Gaps vs. Melisma**:
  * Relies on continuous `10–120 fps` screen capture and custom vertical-band sampling / frosted blur rather than native `NSGlassEffectView` optical refraction + crisp multi-zone pane boundary detection.
  * Positioned as a maximalist desktop-ricing toy (rainbow hue drift, light beams, music visualizers) rather than a zero-distraction, zero-delta native architectural bridge for macOS 27 windows.

### 3.2 Thaw (`thaw-app/Thaw` — Most Advanced OSS `NSGlassEffectView` Implementation)
* **URL**: https://github.com/thaw-app/Thaw (`development` branch actively maintained on macOS 27.2 as of Dec 2026; 13k+ stars; fork of `jordanbaird/Ice`).
* **Verified technical details from source** (`Thaw/Panels/Appearance/MenuBarOverlayPanel.swift`, `Thaw/MenuBar/Appearance/MenuBarPrivateGlass.swift`, `Thaw/MenuBar/Appearance/MenuBarAppearanceManager.swift`):
  * **Window Level**: Positions `MenuBarOverlayPanel` (`NSPanel`, `.borderless`, `.nonactivatingPanel`) at `CGWindowLevelForKey(.statusWindow) - 1` on desktop Spaces, and `CGWindowLevelForKey(.mainMenuWindow) - 1` in fullscreen Spaces (`OverlayPanelPolicyTests.swift`), keeping it strictly *under* the menu bar's text/icons and *above* normal app windows (`normal = 0`).
  * **Private `NSGlassEffectView` Variants**: `MenuBarPrivateGlass.swift` probes `NSGlassEffectView.set_variant:` and restricts values to `0...21` (`safeVariants: ClosedRange<Int> = 0...21`), noting explicitly in code comments: *"The variants that draw something of their own on macOS 27.2; from 22 up they all draw like 0. Some private glass settings abort AppKit outside their range, so nothing else is set."*
  * **Contrast & Scrim Hacks**:
    * `MenuBarIconShade.read(displayID:)` reads actual menu bar icon polarity and sets `glassView.appearance` (`NSAppearance`) so the glass matches the system-drawn icons above it.
    * `MenuBarLiquidGlassFadeView` draws a top-heavy dark linear gradient scrim (`0.96 -> 0.88 -> 0.42 -> 0.0` in Display P3) so menu titles remain readable over bright wallpapers while revealing glass in the lower half.
  * **macOS 27 Gotchas Documented in Source**:
    * *"Unnecessary rebuilds blink the overlay and strand NSGlassEffectView composite appearances."* (`MenuBarAppearanceManager.swift:105`)
    * *"macOS 27 NSView animator alpha finishes in one frame regardless of duration or layer backing; window alpha still works."* (`MenuBarOverlayPanel.swift:580`)
  * **Why it doesn't solve Melisma's problem**: `Thaw` only derives adaptive colors from the **desktop wallpaper** (`WallpaperPalette.swift`) or static user tints. When a maximized app window sits below the menu bar, `Thaw` paints a static/wallpaper-tinted bar over the top edge rather than seamlessly matching the active window's toolbar and rounded corners.

### 3.3 LiquidBar (`jbroma/liquid-bar` — Deepest Reverse-Engineering of `NSGlassEffectView` & `CABackdropLayer`)
* **URL**: https://github.com/jbroma/liquid-bar
* **What it is**: A full Swift/SwiftUI replacement for the macOS menu bar (designed for AeroSpace / tiling setups), NOT a behind-bar enhancer for the native menu bar.
* **Verified technical tricks in `Sources/LiquidBar/BarView.swift` & `Dropdown.swift`**:
  * **Stacking glass without double-sampling**: Sets `glass.setValue(groupUUID, forKey: "_backdropGroupName")` on stacked `NSGlassEffectView`s so upper layers sample what is behind the window rather than the glass layer below them.
  * **Private variants for thin bars**: Notes that regular dropdown glass is too heavy at bar/pill height (`~25 pt`), where the lit rim fills the whole pill. Uses `_variant = 19` (clear glass with a fine bright edge) and `_variant = 11` (lit rim as drawn on macOS's volume overlay).
  * **Stripping `NSGlassEffectView` outer edges**: `BarBackground` extends `StyledGlass` past its bounds (`padding(.horizontal, -12)`, `padding(.top, -12)`, `padding(.bottom, -16)`) and clips/masks it so the glass's built-in bright rim does not clutter the full-width bar.
  * **Direct `CABackdropLayer` filter tuning (`BlurTunedView`)**: Walks sublayers for `CABackdropLayer`, observes `\.filters`, and scales `filters.glassBackground.inputBlurRadius` and `filters.glassBackground.inputBlurFillBlurRadius` (and forces `inputBlurOpacity0...3 = 1` on `.clear` glass).
  * **Performance warning (`BarView.swift:431`)**: *"Glass redraws its insides whenever its frame changes, which cost 300ms of CPU per move."* (Animated sliding selections must fade out the real glass and animate a fake drawn lens instead.)

### 3.4 GlassBar (`bartreardon/GlassBar`)
* **URL**: https://github.com/bartreardon/GlassBar
* **Details**: Built in June 2025 right after WWDC25 for macOS 26 beta 1 (`v1.0.2` released June 17, 2025). Uses `NSGlassEffectView()` to put a frosted/colored/rainbow glass strip behind the Tahoe menu bar.
* **Flaws**: Repository contains only `README.md` + release DMGs (no public Swift source), was never updated past June 2025, and release notes explicitly flag Space-swipe rendering artifacts (*"There can be some UI effects visible when switching screens via three finger swipe gestures"*).

### 3.5 Wallpaper-Editing Apps (`WandelBar`, `Boring Old Menu Bar`, `TopNotch`, `Forehead`)
* **How they work**: Modify a copy of the desktop wallpaper (painting an opaque/blurred/textured strip across the top `N` pixels) and apply it via `NSWorkspace.setDesktopImageURL`.
* **Hard limitations**:
  1. **Cannot follow active windows**: The wallpaper is behind everything; maximized windows sit *on top* of the wallpaper and expose their rounded corners against whatever wallpaper strip was baked in.
  2. **Break dynamic & shuffling wallpapers**: Dynamic/video wallpapers either fail (`WandelBar` skips video wallpaper placeholders) or freeze into static copies, and Space switches cause brief transparent flashes during updates (`Boring Old Menu Bar` troubleshooting).
  3. **macOS 27 breakage**: Golden Gate removed the legacy desktop screenshot call used by `TopNotch` and `Boring Old Menu Bar <= 1.28`, forcing `Boring Old Menu Bar v1.29–1.32` to read Apple's wallpaper store directly (and specifically expand bar height on PROLED XDR displays to cover the Dynamic Island).

---

## 4. Platform Changes: macOS 26 (Tahoe) → macOS 27 (Golden Gate)

Per `publicspace.net/blog/macos-27-menu-bar/` (Oct 2026), `Dynamic Menu Bar` v1.0 release notes (Sept 2026), and `Thaw` source:

1. **Menu bar is now one unified window**: From Big Sur through Tahoe (macOS 26), every right-hand status item was its own mini-window. macOS 27 renders the entire menu bar as a single window, breaking all legacy window-shoving icon managers (`Ice`, `SaneBar`, `Hidden Bar`, older `Bartender`/`Thaw`).
2. **Built-in overflow arrow**: macOS 27 collapses overflowing/notch-colliding icons behind a native arrow, though users cannot curate which items stay visible.
3. **Continuous Liquid Glass slider**: Replaced macOS 26.1's `Clear` vs. `Tinted` toggle with a slider under *System Settings > Appearance > Liquid Glass*. Dragging it to the rightmost stop silently enables *Reduce Transparency*, which forces an opaque grey system bar over wallpaper-based tweaks.
4. **Legacy desktop screenshot API removed**: Silently fails on macOS 27, breaking older wallpaper-capturing notch hiders (`TopNotch`, `Boring Old Menu Bar <= 1.28`).
5. **macOS 27 AppKit quirks**: `NSView.animator().alphaValue` completes in 1 frame regardless of duration; rebuilding `NSGlassEffectView` overlays needlessly causes blinks and strands composite appearances (`Thaw`).

---

## 5. Technical Tricks vs. Real-World User Complaints

### What Tricks Actually Work
* **Underlay Z-ordering**: `statusWindow - 1` (or `mainMenuWindow - 1` in fullscreen Spaces) places a surface behind menu bar glyphs while staying above windows; conversely, `normal - 1` (Melisma's current design) sits *behind* active windows so it cleanly fills rounded top corners and the menu bar gap without covering window chrome or popovers.
* **Outset-clipping `NSGlassEffectView`**: Extending `NSGlassEffectView` past the bar's bounds (`-12` to `-16 pt`) and clipping removes the distracting bright edge/rim that Apple's glass shader draws around bounded pills (`LiquidBar`).
* **`_backdropGroupName` + `_variant` (`0...21`)**: Prevents stacked glass views from double-refracting each other and unlocks rim/blur variations (`Thaw`, `LiquidBar`)—though private KVC keys carry OS-update fragility and App Store rejection risk.
* **Avoid animating `NSGlassEffectView` frames**: Resizing glass triggers ~300 ms CPU spikes (`LiquidBar`), so static or alpha-crossfaded geometry is mandatory.
* **Direct wallpaper-file rendering / non-wallpaper overlays**: Avoids breaking dynamic wallpapers (`Black Menu Bar`, `Dynamic Menu Bar`).

### Recurring User Complaints (Reddit `r/MacOS`, `r/macapps`, Hacker News)
1. **Legibility & contrast regressions**: Tahoe's default clear menu bar makes menu text unreadable over bright/detailed wallpapers; users resent having to enable global *Reduce Transparency* (which flattens the entire OS) just to fix the menu bar.
2. **Fitts's Law regressions**: On Tahoe, throwing the cursor to the top pixel row (`y = 0`) failed to trigger some third-party menu bar items under certain transparency/wallpaper states.
3. **Jarring 26pt rounded corners & "seam" gaps**: Tahoe's aggressive ~26pt window corner radius varies inconsistently across Apple apps (four different radii internally) and third-party/Electron apps, leaving awkward triangular wallpaper/desktop peeks between a maximized window's top corners and the menu bar.
4. **Security & permission friction**: Fixing corner radii with `Liquid Radius` ($6.99) **requires disabling SIP** (and FileVault during install), which security-conscious Mac users refuse to do; meanwhile, live screen-samplers trigger macOS's persistent Screen Recording privacy prompts/indicators.
5. **Visual artifacts on Space switch / multi-display**: Glass overlays flicker or lag during three-finger Space swipes (`GlassBar`, `Thaw` notes) or misalign across mixed-DPI external monitors (`Dynamic Menu Bar` still lists multi-display support as "coming soon" on its landing page).

---

## 6. Market Gap & Opportunity for Melisma

If developed into a commercial indie Mac app, Melisma occupies an **unclaimed product niche** between wallpaper-band utilities and maximalist bar toys:

| Problem / Desire | Existing Solutions | Why They Fall Short | Melisma Opportunity |
| :--- | :--- | :--- | :--- |
| **Seamless window-to-menu-bar fusion** | `Dynamic Menu Bar` ($6.99–$14.99) | Uses continuous 10–120 fps custom blur/vertical-band sampling; noisy visual extras; multi-display still incomplete | **Precision 0-delta backing + clean multi-zone pane split detection** (no muddy toolbar-button smear) + real native `NSGlassEffectView` finish |
| **Hiding Tahoe/27 corner-peek gaps without disabling SIP** | `Liquid Radius` ($6.99) | Requires **SIP disabled** + FileVault off during install | **100% SIP-enabled, user-space `normal - 1` backing** visually fuses maximized window corners with the menu bar without injecting into AppKit |
| **Native Liquid Glass look on the menu bar** | `Thaw`, `GlassBar`, `LiquidBar` | Sample only the wallpaper (or replace the bar entirely); look disconnected above maximized apps | **Window-aware tinted `NSGlassEffectView`** (or hybrid `normal - 1` corner backing + native glass menu bar ribbon) that adapts to the active app |
| **Dynamic/PROLED XDR & Notch / Dynamic Island support** | `Boring Old Menu Bar` ($9.95), `Black Menu Bar` ($0.99) | Static opaque colors only; `Boring Old Menu Bar` edits wallpaper files | Native per-display geometry aware of notch / MacBook Pro PROLED XDR Dynamic Island bar heights, with zero wallpaper modification |

### Commercial Benchmarks
* **Pricing norm**: **$5–$12 one-time** (multi-Mac tiers around **$10–$15**), with a **7- to 14-day cardless trial** (`Dynamic Menu Bar`: $6.99/$9.99/$14.99; `Liquid Radius`: $6.99; `Boring Old Menu Bar`: $9.95; `Black Menu Bar`: $0.99 MAS).
* **Distribution**: Direct notarized `.dmg` (essential if using ScreenCaptureKit / Accessibility / any non-sandboxed window-list APIs; MAS is viable only for minimal sandboxed overlays like `Black Menu Bar`).
* **Differentiating positioning**: *"Make any maximized app—Safari, Finder, Xcode, or Electron IDEs—flow seamlessly into macOS 27's Liquid Glass menu bar with zero corner gaps, zero toolbar smear, and SIP intact."*
