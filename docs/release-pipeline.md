# Melisma Release & Hybrid Distribution Pipeline Design

> Target: **OSS-First (GitHub + Personal Homebrew Tap) → Seamless upgrade to Notarized Paid Hybrid ("Maccy" model)** with zero architectural rewrite.

---

## 1. Release Modes (`build.sh` / `release.sh`)

| Mode | Purpose | Flags & Signing | Output |
| :--- | :--- | :--- | :--- |
| `./build.sh` (default `dev`) | Local daily iteration | `-O -D DEBUG`, `Melisma Dev` local cert (preserves TCC Screen Recording grant) | `/Applications/Melisma.app` (auto-launch) |
| `./scripts/release.sh oss` | Free GitHub Releases + Homebrew Tap | `-O` (no `DEBUG`), ad-hoc or local cert, clean `.app` + `.dmg` + `.sha256` | `dist/Melisma-<ver>-<arch>.dmg` |
| `./scripts/release.sh notarize` | Paid Hybrid / Public Notarized Build | `-O`, Hardened Runtime (`--options runtime --timestamp`), `Developer ID Application`, `xcrun notarytool submit --wait`, `xcrun stapler staple`, `spctl --assess` | `dist/Melisma-<ver>-<arch>.dmg` (Gatekeeper-clean) |

### Architecture & License Decisions (Finalized)
- **Architecture**: **Apple Silicon only (`arm64`)**, `LSMinimumSystemVersion = 15.0` — matches notched MacBooks, PROLED XDR, and macOS 26/27 primary audience with minimal binary size.
- **License**: **GPL-3.0** — keeps the code auditable/open while preventing closed-source paid clones, aligned with a future "Maccy"-style notarized hybrid build.

---

## 2. Pre-Release Code Hygiene (Required Before Public Commit)

1. **Gate `/tmp` debug writes under `#if DEBUG`**:
   - `Sources/ColorSampler.swift` (`/tmp/melisma_excluded.txt`)
   - `Sources/main.swift` (`/tmp/melisma_state.txt`)
   - Release builds write **zero** files to `/tmp` and make **zero** background network requests (connects to GitHub only when you manually click **Check for Updates**).
2. **Multi-display "Displays have separate Spaces = OFF" guard**:
   - In `ScreenGeometry.allScreens()` (`Sources/BackingOverlay.swift`), check `NSScreen.screensHaveSeparateSpaces`; if `false` and `screen != primary`, set `menuBarHeight = 0` and skip top menu bar overlay on that secondary screen so it never paints over the top 24pt of a barless monitor.
3. **Purple recording indicator disclosure**:
   - Keep `Smart Burst` (`SCScreenshotManager`) as the default clean mode.
   - Add a concise subtitle/tooltip next to `60fps Stream` (`SCStream`) noting that macOS displays its system screen-recording indicator while active.
4. **Permissions onboarding polish**:
   - When `hasPermission == false`, provide a one-click button in the popover opening `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` plus a "Restart Melisma" action after granting permission.

---

## 3. Localization (`en` Default + `ko`, Pure `swiftc` Compatible)

No Xcode project needed — standard macOS bundle `.lproj` layout works natively with `swiftc`:

```text
Resources/
  AppIcon.icns
  en.lproj/
    InfoPlist.strings       # NSScreenCaptureUsageDescription (EN)
    Localizable.strings     # All UI strings (EN default)
  ko.lproj/
    InfoPlist.strings       # NSScreenCaptureUsageDescription (KO)
    Localizable.strings     # All UI strings (KO)
```

- Set `CFBundleDevelopmentRegion = en` in `Info.plist`.
- Wrap all hardcoded strings in `ControlPopover.swift`, `ColorSampler.swift` (`"흰 글씨"` / `"검정 글씨"`), and `main.swift` (`activeSummary` / status strings) via a tiny `L(_ key: String) -> String` helper calling `Bundle.main.localizedString(forKey:value:table:)`.
- `build.sh` copies `Resources/*` into `Melisma.app/Contents/Resources/`.

---

## 4. App Icon & Visual Assets

- Generate a clean `1024×1024` master icon representing Melisma's core visual (seamless top menu-bar fusion over a rounded display corner, macOS squircle proportions, crisp on both dark & light Dock/Finder).
- Convert via `sips` + `iconutil -c icns` → `Resources/AppIcon.icns`.
- Add `<key>CFBundleIconFile</key><string>AppIcon</string>` to `Info.plist`.
- Record 1–2 short (10–15s) before/after clips (dark mode PROLED / light-to-dark switch) converted to lightweight `.mp4`/`.gif` for `README.md`, `r/macapps`, and `Show HN`.

---

## 5. Notarization & Hybrid Upgrade Path

### Signing & Notarization Setup (One-Time When Joining Apple Developer Program, $99/yr)
1. Install `Developer ID Application` certificate in login keychain.
2. Store App Store Connect API key or app-specific password once:
   ```bash
   xcrun notarytool store-credentials "MelismaNotary" \
     --apple-id "<APPLE_ID>" --team-id "<TEAM_ID>" --password "<APP_SPECIFIC_PW>"
   ```
3. `Entitlements.plist` (non-sandboxed Hardened Runtime, minimal):
   ```xml
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
       <key>com.apple.security.automation.apple-events</key>
       <false/>
   </dict>
   </plist>
   ```
   *(No extra hardened-runtime exceptions needed: Melisma uses zero JIT, zero unsigned dylibs, zero background network sockets.)*
4. `scripts/release.sh notarize` executes:
   - `codesign --force --deep --options runtime --timestamp --entitlements Entitlements.plist --sign "$DEVELOPER_ID" "$APP_DIR"`
   - `codesign --verify --deep --strict "$APP_DIR"`
   - Package `.dmg` via `hdiutil create -volname Melisma -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"`
   - `codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG_PATH"`
   - `xcrun notarytool submit "$DMG_PATH" --keychain-profile "MelismaNotary" --wait`
   - `xcrun stapler staple "$DMG_PATH"`
   - `spctl -a -t open --context context:primary-signature -vvv "$DMG_PATH"`

### Auto-Update Strategy
- **Phase 1 (OSS v1.1+)**: Zero third-party dependencies — manual user-triggered in-app **Check for Updates & Relaunch** (`Sources/UpdateChecker.swift`) querying GitHub Releases API over HTTPS with strict host allowlisting, `CryptoKit` SHA-256 DMG verification against `.dmg.sha256`, `codesign --verify --deep --strict`, and atomic `.app` swap (plus DMG fallback for read-only/translocated bundles), preserving zero background network activity.
- **Phase 2 (Notarized Hybrid)**: Bundle **Sparkle 2** (`Sparkle.framework` embedded in `Contents/Frameworks/` + `@rpath` + `SUFeedURL` pointing to `appcast.xml` hosted on GitHub Releases + EdDSA signing key).

### Commercial Hybrid Checkout (When Organic Pull Crosses Milestone)
- **Trigger**: e.g., 500+ GitHub stars or strong demand for notarized 1-click DMG.
- **Model ("Maccy" pattern)**:
  - Source remains public on `github.com/melisma-app/Melisma` (free to build from source or install via Homebrew).
  - Paid convenience build ($5.99–$7.99 one-time or PWYW, notarized + Sparkle auto-updates) via **Polar.sh** or **Paddle** (do **not** use Lemon Squeezy — shutting down Mar 31, 2027).
  - Note for South Korea solo developer: Register `개인사업자` + file VAT zero-rate (`영세율 0%` with `외화입금증명서`) and May `종합소득세` once transitioning from hobby donations to continuous commercial sales.

---

## 6. Repository & Homebrew Tap Layout

```text
Melisma/
  Sources/
    BackingOverlay.swift
    ColorSampler.swift
    ControlPopover.swift
    LiveColorStream.swift
    Localization.swift
    UpdateChecker.swift
    main.swift
  Resources/
    AppIcon.icns
    en.lproj/{InfoPlist,Localizable}.strings
    ko.lproj/{InfoPlist,Localizable}.strings
    ja.lproj/{InfoPlist,Localizable}.strings
    zh-Hans.lproj/{InfoPlist,Localizable}.strings
    zh-Hant.lproj/{InfoPlist,Localizable}.strings
  scripts/
    build-icon.sh
    release.sh
  docs/
    existing-apps.md
    liquid-glass-internals.md
    sdk-and-architecture.md
    release-pipeline.md
  build.sh
  Entitlements.plist
  Info.plist
  LICENSE
  README.md
  .gitignore
```

- Personal Homebrew Tap (`github.com/melisma-app/homebrew-tap`): `Casks/melisma.rb` pointing to GitHub Release `.dmg` + SHA-256 (with `caveats` for ad-hoc Phase 1, cleanly removed once notarized in Phase 2).
