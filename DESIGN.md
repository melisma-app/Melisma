# Melisma Design System

> Velvet Twilight Nocturnal Studio visual identity for **Melisma** (`docs/index.html`, `docs/styles.css`, `docs/app.js`, and promo suite in `docs/assets/promo/`). Pairs continuous full-bleed Display P3 twilight gradation in the hero with deep obsidian-indigo (`#090d1a`) nocturnal studio continuity across every post-hero stage.

## 1. Visual World & Anti-Slop Mandate

- **Spatial signature**: Asymmetric off-axis hero geometry anchored by Melisma's v8 concentric corner icon (`melisma-icon-128.png`) on the upper-left and a commanding flush top-right macOS Tahoe desktop frame (`.hero-window`, `border-bottom-left-radius: 44px`, `71%` desktop width, `max-height: 61vh`) with the macOS menu bar and hardware notch centered strictly **inside** the frame at 50% across every viewport width (zero 100%-width protruding menu bar).
- **Navigation architecture**: Whisper-quiet top-left hero links (`Proof`, `Controls`, `Install`, `GitHub`), paired with a compact floating dark-glass navigation pill (`#floating-nav`, `position: fixed; top: 14px`) that glides in smoothly (`opacity` + `translateY`) only after scrolling past the hero (`scrollY > 360`). Every anchored section declares `scroll-margin-top: 84px`.
- **Post-hero continuity**: Deep obsidian-indigo nocturnal studio ground (`#090d1a`) with subtle low-luminance ambient twilight washes behind focal stages (`#proof`, `#controls`). No neon halos, no CSS gridlines, no eyebrow kickers above headings, no generic SaaS icon-card walls, and zero em-dashes in visible copy.
- **Native app proof**: Paired sub-pixel-registered English macOS Tahoe OFF vs ON scenes (`docs/assets/scenes/*.webp`), a live 400% corner-seam optical loupe (`#loupe-canvas-off` / `#loupe-canvas-on`), and an interactive 320px macOS Tahoe Liquid Glass `ControlPopover` replica driving a real-time 64-stop Display P3 spectrum canvas.

## 2. Color Tokens (Velvet Twilight Nocturnal Studio)

### Surfaces, Ink & Hairlines
| Token | Value | Role |
| :--- | :--- | :--- |
| `--bg-ground` | `#090d1a` | Primary nocturnal studio ground across all post-hero stages |
| `--bg-surface` | `#101627` | Stage panels, install panes, optical loupe shell |
| `--bg-elevated` | `#151d33` | Active strip selections and recessed controls |
| `--bg-glass` | `rgba(16, 22, 40, 0.76)` | Floating nav pill and macOS Tahoe Liquid Glass popover backing |
| `--ink-primary` | `#f9f8f6` | Primary headings, monumental wordmark, high-contrast tagline (`>= 10:1` over hero lower scrim) |
| `--ink-secondary` | `rgba(244, 245, 250, 0.76)` | Body descriptions, subheadings, quiet metadata |
| `--ink-quiet` | `rgba(235, 239, 252, 0.56)` | Tabular metrics, captions, version labels |
| `--ink-dark` | `#0e1322` | Primary pill CTA text on `#f9f8f6` button fill |
| `--hairline` | `rgba(244, 246, 255, 0.10)` | Quiet inset separation rings and ledger dividers |
| `--hairline-strong` | `rgba(244, 246, 255, 0.18)` | Hover hairline elevation |

### Velvet Twilight Display P3 Atmospheric Stops
| Token | Value | Role |
| :--- | :--- | :--- |
| `--twilight-deep` | `#091024` | Upper-left nocturnal twilight anchor |
| `--twilight-cobalt` | `#23489d` | Mid-upper cobalt atmosphere |
| `--twilight-iris` | `#5957a2` | Mid-spectrum iris bridge and ambient studio wash |
| `--twilight-orchid` | `#99628d` | Warm orchid inflection |
| `--twilight-peach` | `#be7d6d` | Lower-right twilight warmth before dark lower scrim |
| `--accent-warm` | `#f2be9f` | Focus outlines, italic numerals, active strip ring |
| `--accent-cool` | `#93b4ff` | Live telemetry readout, 64-stop luminance curve, slider accent |

## 3. Typography (`Newsreader Variable Italic` + `Mona Sans Variable` — Self-Hosted)

- **Unified Brand & Display Italic**: `Newsreader` Variable Italic (`opsz 6..72`, `wght 300..600`, self-hosted) is used uniformly across every italic and brand mark on the site: the monumental hero wordmark (`#hero-wordmark`, `clamp(4.1rem, 12.6vw, 11.8rem)`, weight `360`, `opsz 72`), the upper-left header brand (`25px`, `opsz 26`), the floating scroll nav brand (`19px`, `opsz 20`), the footer brand (`28px`, `opsz 28`), and every section heading `<em>` accent (`#f3dfd5`, `1.06em`, `opsz 48`). Preloaded via `<link rel="preload" as="font">`.
- **Pointer-Driven Internal Wordmark Gradation**: On pointer hover, `#hero-wordmark` remains physically poised (zero bouncing letters) while a damped 60/120Hz Display P3 light gradient flows *inside* the letterforms tracking the cursor (`background-clip: text`), auto-stopping at 0% idle CPU when settled.
- **Section Headings**: `Mona Sans` (`clamp(1.95rem, 3.6vw, 3.1rem)`, weight `430`, line-height `1.08`, tracking `-0.03em`) paired with `Newsreader` Italic accent phrases (`<em>`).
- **Body & UI Sans**: `Mona Sans Variable` (`15.5px` section subheadings, `13.5–14.5px` body copy, measure `<= 60ch`, `tabular-nums` on telemetry and slider readouts).
- **Technical & CLI Monospace**: `ui-monospace, "SF Mono", Menlo, Monaco, monospace` used strictly for shell commands, Swift API identifiers, and Display P3 stop metrics.

## 4. Radii, Elevation & Liquid Glass Surface Craft

- **Hero Frame**: `border-bottom-left-radius: 44px` (desktop), `20px` full radius (mobile).
- **Primary Stages & Popover**: `22px` outer radius (`compare-stage`, `popover-shell`), `14px` inner Liquid Glass cards (`lg-card`), `18px` panes (`loupe-bar`, `install-pane`).
- **Primary Pill CTA (`.btn-glow`)**: `999px` pill, height `44px`, `#f9f8f6` fill with subtle top luminous inset rim (`inset 0 1px 0 rgba(255,255,255,0.9)`).
- **Zero Layout Shift Copy Triggers**: Fixed `min-width` + icon swap so copying Homebrew or `xattr` commands never shifts surrounding controls.

## 5. Motion, Performance & Interaction Rules

- **Easing**: `--ease-out: cubic-bezier(0.23, 1, 0.32, 1)`, `--ease-fluid: cubic-bezier(0.32, 0.72, 0, 1)`.
- **Hero Crossfade**: Compositor-only `opacity` crossfade (`360ms var(--ease-fluid)`) between stacked `*-off.webp` and `*-on.webp` layers. Secondary scenes load lazily on demand and await `img.decode()` before swapping.
- **64-Stop Spectrum Visualizer**: On-demand `requestAnimationFrame` exponential interpolation (`tau = 0.085s`) that automatically stops rendering once converged (0% idle CPU, mirroring `BackingOverlay.swift`'s `CADisplayLink`).
- **Pointer-Fine Hover Gating**: All hover styles live strictly inside `@media (hover: hover) and (pointer: fine)`.
- **Reduced Motion**: `@media (prefers-reduced-motion: reduce)` disables transforms/smooth scroll and replaces motion with calm `180ms ease` opacity fades.
- **Asset Payload Discipline**: Initial viewport eagerly fetches only `mixed-on.webp`, `mixed-off.webp`, `melisma-icon-128.png`, `favicon-64.png`, and fonts (total initial transfer `<= 1.0 MB`). Strip thumbnails use `loading="lazy" decoding="async"`.
